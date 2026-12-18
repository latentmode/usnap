import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public final class AnnotationRenderer {
    public static let shared = AnnotationRenderer()

    private var _ciContext: CIContext?
    private var cachedBaseCIImageID: ObjectIdentifier?
    private var cachedBaseCIImage: CIImage?
    private struct BlurCacheKey: Hashable {
        let imageID: ObjectIdentifier
        let x: Int
        let y: Int
        let w: Int
        let h: Int
        let style: BlurStyle
        let scaleTenths: Int
    }
    private var blurPatchCache: [BlurCacheKey: CGImage] = [:]
    private let maxBlurCacheEntries = 24
    private static let sharedColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private init() {}

    private func ciContext() -> CIContext {
        if let existing = _ciContext {
            return existing
        }
        let ctx = CIContext(options: [
            .useSoftwareRenderer: false,
            .cacheIntermediates: false
        ])
        _ciContext = ctx
        return ctx
    }

    private func cachedCIImage(for cgImage: CGImage) -> CIImage {
        let id = ObjectIdentifier(cgImage)
        if cachedBaseCIImageID == id, let existing = cachedBaseCIImage {
            return existing
        }
        let ci = CIImage(cgImage: cgImage)
        cachedBaseCIImageID = id
        cachedBaseCIImage = ci
        return ci
    }

    /// Releases GPU/CoreImage buffers and cached blur patches when editor windows close.
    public func releaseCaches() {
        blurPatchCache.removeAll(keepingCapacity: false)
        cachedBaseCIImage = nil
        cachedBaseCIImageID = nil
        _ciContext?.clearCaches()
        _ciContext = nil
    }

    // MARK: - Coordinate-safe CGImage drawing in a flipped (top-left origin) CGContext

    public func drawImageTopLeft(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: 0, y: rect.minY + rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        context.restoreGState()
    }

    // MARK: - Full Document Drawing (assumes flipped top-left coordinate system in logical points)

    public func draw(
        baseImage: CGImage,
        logicalSize: CGSize,
        pixelScale: CGFloat,
        annotations: [Annotation],
        editingAnnotationID: UUID? = nil,
        skipBaseImage: Bool = false,
        in ctx: CGContext
    ) {
        let canvasRect = CGRect(origin: .zero, size: logicalSize)

        // 1. Base screenshot (skipped on live GPU canvas where CALayer already composites the base texture!)
        if !skipBaseImage {
            drawImageTopLeft(baseImage, in: canvasRect, context: ctx)
        }

        // 2. Render blur/pixelate annotations first (or in exact z-order so arrows/text on top stay sharp!)
        // Rendering in exact z-order matches Monosnap: if you blur first and draw arrow/text over it, they stay crisp;
        // if you draw a blur later over something, it blurs the base screenshot region.
        let baseCI = annotations.contains(where: {
            if case .blur = $0.kind { return true }
            return false
        }) ? cachedCIImage(for: baseImage) : nil

        for annotation in annotations {
            let skipText = (annotation.id == editingAnnotationID)
            drawAnnotation(
                annotation,
                baseImage: baseImage,
                baseCIImage: baseCI,
                logicalSize: logicalSize,
                pixelScale: pixelScale,
                skipTextBody: skipText,
                in: ctx
            )
        }
    }

    public func drawAnnotation(
        _ annotation: Annotation,
        baseImage: CGImage? = nil,
        baseCIImage: CIImage?,
        logicalSize: CGSize,
        pixelScale: CGFloat,
        skipTextBody: Bool = false,
        in ctx: CGContext
    ) {
        switch annotation.kind {
        case .arrow(let start, let end):
            drawTaperedArrow(from: start.cgPoint, to: end.cgPoint, color: annotation.color, size: annotation.size, in: ctx)

        case .rectangle(let rect):
            drawRectangle(rect.cgRect, color: annotation.color, strokeWidth: annotation.strokeWidth, in: ctx)

        case .line(let start, let end):
            drawLine(from: start.cgPoint, to: end.cgPoint, color: annotation.color, strokeWidth: annotation.strokeWidth, in: ctx)

        case .ellipse(let rect):
            drawEllipse(rect.cgRect, color: annotation.color, strokeWidth: annotation.strokeWidth, in: ctx)

        case .freehand(let points):
            drawFreehand(points.map(\.cgPoint), color: annotation.color, strokeWidth: annotation.strokeWidth, in: ctx)

        case .text(let origin, let text):
            guard !skipTextBody, !text.isEmpty else { return }
            drawOutlinedText(text, at: origin.cgPoint, color: annotation.color, fontSize: annotation.fontSize, in: ctx)

        case .callout(let start, let end, let text, let textOrigin):
            drawTaperedArrow(from: start.cgPoint, to: end.cgPoint, color: annotation.color, size: annotation.size, in: ctx)
            if !skipTextBody && !text.isEmpty {
                drawOutlinedText(text, at: textOrigin.cgPoint, color: annotation.color, fontSize: annotation.fontSize, centeredAtOrigin: true, in: ctx)
            }

        case .blur(let rect, let style):
            guard let baseCIImage else { return }
            drawBlur(
                rect: rect.cgRect,
                style: style,
                blockScale: annotation.pixelateScale,
                baseImage: baseImage,
                baseCIImage: baseCIImage,
                logicalSize: logicalSize,
                pixelScale: pixelScale,
                in: ctx
            )
        }
    }

    // MARK: - Monosnap-style Tapered Arrow

    private func drawTaperedArrow(
        from start: CGPoint,
        to end: CGPoint,
        color: ColorRGBA,
        size: CGFloat,
        in ctx: CGContext
    ) {
        let path = TaperedArrowGeometry.makePath(from: start, to: end, size: size)

        // Subtle drop shadow behind the arrow
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: 1.5),
            blur: 3.5,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.24)
        )
        ctx.addPath(path)
        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // Subtle glossy dimensional gradient fill (matches Monosnap's crisp sheen)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()

        let lightColor = color.adjustedBrightness(1.14).cgColor
        let midColor = color.cgColor
        let deepColor = color.adjustedBrightness(0.86).cgColor

        if let gradient = CGGradient(
            colorsSpace: Self.sharedColorSpace,
            colors: [lightColor, midColor, deepColor] as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            let bounds = path.boundingBoxOfPath
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: bounds.minX, y: bounds.minY),
                end: CGPoint(x: bounds.maxX, y: bounds.maxY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()
    }

    // MARK: - Shapes & Freehand

    private func drawRectangle(_ rect: CGRect, color: ColorRGBA, strokeWidth: CGFloat, in ctx: CGContext) {
        let std = rect.standardized
        guard std.width >= 1 || std.height >= 1 else { return }

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: 1.2),
            blur: 2.8,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.22)
        )
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(strokeWidth)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        let cornerRadius = min(4.0, min(std.width, std.height) * 0.15)
        let path = CGPath(roundedRect: std, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawEllipse(_ rect: CGRect, color: ColorRGBA, strokeWidth: CGFloat, in ctx: CGContext) {
        let std = rect.standardized
        guard std.width >= 1 || std.height >= 1 else { return }

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: 1.2),
            blur: 2.8,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.22)
        )
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(strokeWidth)
        ctx.strokeEllipse(in: std)
        ctx.restoreGState()
    }

    private func drawLine(from start: CGPoint, to end: CGPoint, color: ColorRGBA, strokeWidth: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: 1.2),
            blur: 2.5,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.22)
        )
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(strokeWidth)
        ctx.setLineCap(.round)
        ctx.move(to: start)
        ctx.addLine(to: end)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawFreehand(_ points: [CGPoint], color: ColorRGBA, strokeWidth: CGFloat, in ctx: CGContext) {
        guard !points.isEmpty else { return }
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: 1.0),
            blur: 2.0,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.18)
        )
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(strokeWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        if points.count == 1 {
            let p = points[0]
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: CGRect(x: p.x - strokeWidth * 0.5, y: p.y - strokeWidth * 0.5, width: strokeWidth, height: strokeWidth))
        } else {
            ctx.move(to: points[0])
            if points.count == 2 {
                ctx.addLine(to: points[1])
            } else {
                for i in 1..<(points.count - 1) {
                    let mid = CGPoint(
                        x: (points[i].x + points[i + 1].x) * 0.5,
                        y: (points[i].y + points[i + 1].y) * 0.5
                    )
                    ctx.addQuadCurve(to: mid, control: points[i])
                }
                if let last = points.last {
                    ctx.addLine(to: last)
                }
            }
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    // MARK: - Monosnap-style Outlined Text

    public static func textFont(size: CGFloat) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: .bold)
    }

    public static func measureText(_ text: String, fontSize: CGFloat) -> CGSize {
        let displayText = text.isEmpty ? " " : text
        let font = textFont(size: fontSize)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph
        ]
        let rect = (displayText as NSString).boundingRect(
            with: CGSize(width: 2400, height: 2400),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        let pad = max(6.0, fontSize * 0.24)
        return CGSize(
            width: ceil(rect.width) + pad * 2,
            height: ceil(rect.height) + pad * 2
        )
    }

    public static func textRect(
        text: String,
        origin: CGPoint,
        fontSize: CGFloat,
        centeredAtOrigin: Bool
    ) -> CGRect {
        let sz = measureText(text, fontSize: fontSize)
        if centeredAtOrigin {
            return CGRect(
                x: origin.x - sz.width * 0.5,
                y: origin.y - sz.height * 0.5,
                width: sz.width,
                height: sz.height
            )
        } else {
            return CGRect(origin: origin, size: sz)
        }
    }

    private func drawOutlinedText(
        _ text: String,
        at origin: CGPoint,
        color: ColorRGBA,
        fontSize: CGFloat,
        centeredAtOrigin: Bool = false,
        in ctx: CGContext
    ) {
        let font = Self.textFont(size: fontSize)
        let pad = max(6.0, fontSize * 0.24)
        let outerRect = Self.textRect(text: text, origin: origin, fontSize: fontSize, centeredAtOrigin: centeredAtOrigin)
        let drawRect = outerRect.insetBy(dx: pad, dy: pad)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2

        // Crisp white halo for colorful/dark text; dark charcoal halo for white text
        let outlineNSColor: NSColor = color.luminance > 0.88
            ? NSColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 0.92)
            : NSColor.white

        let strokeAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph,
            .strokeColor: outlineNSColor,
            .strokeWidth: 26.0
        ]

        let fillAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph,
            .foregroundColor: color.nsColor
        ]

        NSGraphicsContext.saveGraphicsState()
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.current = nsCtx

        // Pass 1: thick rounded white outline + subtle drop shadow
        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.setShadow(
            offset: CGSize(width: 0, height: 1.5),
            blur: 3.5,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.30)
        )
        (text as NSString).draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: strokeAttrs)
        ctx.restoreGState()

        // Pass 2: clean solid foreground fill
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        (text as NSString).draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: fillAttrs)
        ctx.restoreGState()

        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: - Pixelate / Gaussian Blur

    private func drawBlur(
        rect: CGRect,
        style: BlurStyle,
        blockScale: CGFloat,
        baseImage: CGImage?,
        baseCIImage: CIImage,
        logicalSize: CGSize,
        pixelScale: CGFloat,
        in ctx: CGContext
    ) {
        let clippedLogical = rect.standardized.intersection(CGRect(origin: .zero, size: logicalSize))
        guard clippedLogical.width >= 2, clippedLogical.height >= 2 else { return }

        // Convert top-left logical rect to bottom-left pixel rect for CoreImage
        let imgHeightPx = baseCIImage.extent.height
        let pxRect = CGRect(
            x: clippedLogical.minX * pixelScale,
            y: imgHeightPx - (clippedLogical.maxY * pixelScale),
            width: clippedLogical.width * pixelScale,
            height: clippedLogical.height * pixelScale
        ).integral.intersection(baseCIImage.extent)

        guard pxRect.width >= 2, pxRect.height >= 2 else { return }

        let cacheKey: BlurCacheKey? = baseImage.map {
            BlurCacheKey(
                imageID: ObjectIdentifier($0),
                x: Int(pxRect.minX),
                y: Int(pxRect.minY),
                w: Int(pxRect.width),
                h: Int(pxRect.height),
                style: style,
                scaleTenths: Int(round(blockScale * pixelScale * 10))
            )
        }

        let cgPatch: CGImage
        if let key = cacheKey, let cached = blurPatchCache[key] {
            cgPatch = cached
        } else {
            let clampedInput = baseCIImage.clampedToExtent()
            let filtered: CIImage?

            switch style {
            case .pixelate:
                let filter = CIFilter(name: "CIPixellate")
                filter?.setValue(clampedInput, forKey: kCIInputImageKey)
                filter?.setValue(max(4.0, blockScale * pixelScale), forKey: kCIInputScaleKey)
                filter?.setValue(CIVector(x: pxRect.minX, y: pxRect.minY), forKey: kCIInputCenterKey)
                filtered = filter?.outputImage?.cropped(to: pxRect)

            case .gaussian:
                let filter = CIFilter(name: "CIGaussianBlur")
                filter?.setValue(clampedInput, forKey: kCIInputImageKey)
                filter?.setValue(max(4.0, blockScale * 0.85 * pixelScale), forKey: kCIInputRadiusKey)
                filtered = filter?.outputImage?.cropped(to: pxRect)
            }

            guard let outputCI = filtered,
                  let rendered = ciContext().createCGImage(outputCI, from: pxRect) else {
                return
            }

            if let key = cacheKey {
                if blurPatchCache.count >= maxBlurCacheEntries {
                    blurPatchCache.removeAll(keepingCapacity: true)
                }
                blurPatchCache[key] = rendered
            }
            cgPatch = rendered
        }

        ctx.saveGState()
        ctx.clip(to: clippedLogical)
        drawImageTopLeft(cgPatch, in: clippedLogical, context: ctx)
        ctx.restoreGState()
    }

    // MARK: - Selection Overlay & Handles

    public static func handles(for annotation: Annotation) -> [(ControlHandle, CGPoint)] {
        switch annotation.kind {
        case .arrow(let s, let e), .line(let s, let e):
            return [(.startPoint, s.cgPoint), (.endPoint, e.cgPoint)]
        case .rectangle(let r), .ellipse(let r), .blur(let r, _):
            let rect = r.cgRect.standardized
            return [
                (.topLeft, CGPoint(x: rect.minX, y: rect.minY)),
                (.topRight, CGPoint(x: rect.maxX, y: rect.minY)),
                (.bottomLeft, CGPoint(x: rect.minX, y: rect.maxY)),
                (.bottomRight, CGPoint(x: rect.maxX, y: rect.maxY))
            ]
        case .callout(let s, let e, _, let textOrigin):
            return [
                (.startPoint, s.cgPoint),
                (.endPoint, e.cgPoint),
                (.textPosition, textOrigin.cgPoint)
            ]
        case .text, .freehand:
            return []
        }
    }

    public static func boundingBox(for annotation: Annotation) -> CGRect {
        switch annotation.kind {
        case .arrow(let s, let e):
            return TaperedArrowGeometry.makePath(from: s.cgPoint, to: e.cgPoint, size: annotation.size).boundingBoxOfPath
        case .line(let s, let e):
            return CGRect(x: min(s.x, e.x), y: min(s.y, e.y), width: abs(e.x - s.x), height: abs(e.y - s.y))
                .insetBy(dx: -annotation.strokeWidth, dy: -annotation.strokeWidth)
        case .rectangle(let r), .ellipse(let r):
            return r.cgRect.standardized.insetBy(dx: -annotation.strokeWidth * 0.5, dy: -annotation.strokeWidth * 0.5)
        case .blur(let r, _):
            return r.cgRect.standardized
        case .freehand(let pts):
            guard let first = pts.first else { return .zero }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in pts {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                .insetBy(dx: -annotation.strokeWidth, dy: -annotation.strokeWidth)
        case .text(let origin, let text):
            return textRect(text: text, origin: origin.cgPoint, fontSize: annotation.fontSize, centeredAtOrigin: false)
        case .callout(let s, let e, let text, let textOrigin):
            let arrowBox = TaperedArrowGeometry.makePath(from: s.cgPoint, to: e.cgPoint, size: annotation.size).boundingBoxOfPath
            let txtBox = textRect(text: text, origin: textOrigin.cgPoint, fontSize: annotation.fontSize, centeredAtOrigin: true)
            return arrowBox.union(txtBox)
        }
    }

    public static func hitTestHandle(
        point: CGPoint,
        annotation: Annotation,
        tolerance: CGFloat = 10.0
    ) -> ControlHandle? {
        for (handle, pos) in handles(for: annotation) {
            if hypot(point.x - pos.x, point.y - pos.y) <= tolerance {
                return handle
            }
        }
        return nil
    }

    public static func hitTest(
        point: CGPoint,
        annotation: Annotation,
        tolerance: CGFloat = 9.0
    ) -> Bool {
        switch annotation.kind {
        case .arrow(let s, let e):
            let path = TaperedArrowGeometry.makePath(from: s.cgPoint, to: e.cgPoint, size: annotation.size)
            if path.contains(point) { return true }
            return TaperedArrowGeometry.distanceToSegment(point: point, a: s.cgPoint, b: e.cgPoint) <= max(tolerance, annotation.size * 1.4)

        case .line(let s, let e):
            return TaperedArrowGeometry.distanceToSegment(point: point, a: s.cgPoint, b: e.cgPoint) <= max(tolerance, annotation.strokeWidth * 0.8 + 4)

        case .rectangle(let r):
            let rect = r.cgRect.standardized
            let outer = rect.insetBy(dx: -(annotation.strokeWidth * 0.5 + tolerance), dy: -(annotation.strokeWidth * 0.5 + tolerance))
            let inner = rect.insetBy(dx: annotation.strokeWidth * 0.5 + tolerance, dy: annotation.strokeWidth * 0.5 + tolerance)
            return outer.contains(point) && (inner.isNull || inner.width <= 0 || inner.height <= 0 || !inner.contains(point))

        case .ellipse(let r):
            let rect = r.cgRect.standardized
            guard rect.width > 1, rect.height > 1 else { return false }
            let cx = rect.midX, cy = rect.midY
            let rx = rect.width * 0.5, ry = rect.height * 0.5
            let pad = annotation.strokeWidth * 0.5 + tolerance
            let nxOuter = (point.x - cx) / max(1, rx + pad)
            let nyOuter = (point.y - cy) / max(1, ry + pad)
            let insideOuter = (nxOuter * nxOuter + nyOuter * nyOuter) <= 1.0
            if rx <= pad || ry <= pad { return insideOuter }
            let nxInner = (point.x - cx) / max(1, rx - pad)
            let nyInner = (point.y - cy) / max(1, ry - pad)
            let insideInner = (nxInner * nxInner + nyInner * nyInner) < 1.0
            return insideOuter && !insideInner

        case .freehand(let pts):
            guard !pts.isEmpty else { return false }
            let thresh = max(tolerance, annotation.strokeWidth * 0.8 + 4)
            if pts.count == 1 {
                return hypot(point.x - pts[0].x, point.y - pts[0].y) <= thresh
            }
            for i in 0..<(pts.count - 1) {
                if TaperedArrowGeometry.distanceToSegment(point: point, a: pts[i].cgPoint, b: pts[i + 1].cgPoint) <= thresh {
                    return true
                }
            }
            return false

        case .text(let origin, let text):
            let rect = textRect(text: text, origin: origin.cgPoint, fontSize: annotation.fontSize, centeredAtOrigin: false)
            return rect.insetBy(dx: -4, dy: -4).contains(point)

        case .callout(let s, let e, let text, let textOrigin):
            let txtBox = textRect(text: text, origin: textOrigin.cgPoint, fontSize: annotation.fontSize, centeredAtOrigin: true)
            if txtBox.insetBy(dx: -4, dy: -4).contains(point) { return true }
            let path = TaperedArrowGeometry.makePath(from: s.cgPoint, to: e.cgPoint, size: annotation.size)
            if path.contains(point) { return true }
            return TaperedArrowGeometry.distanceToSegment(point: point, a: s.cgPoint, b: e.cgPoint) <= max(tolerance, annotation.size * 1.4)

        case .blur(let r, _):
            return r.cgRect.standardized.insetBy(dx: -4, dy: -4).contains(point)
        }
    }

    public static func hitTestTopmost(
        point: CGPoint,
        in annotations: [Annotation],
        tolerance: CGFloat = 9.0
    ) -> Annotation? {
        for annotation in annotations.reversed() {
            if hitTest(point: point, annotation: annotation, tolerance: tolerance) {
                return annotation
            }
        }
        return nil
    }

    // MARK: - Offscreen Retina Rendering & Export

    public func renderCGImage(snapshot: EditorSnapshot) -> CGImage? {
        let pixelWidth = max(1, Int(round(snapshot.logicalSize.width * snapshot.pixelScale)))
        let pixelHeight = max(1, Int(round(snapshot.logicalSize.height * snapshot.pixelScale)))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        // Flip to top-left origin in logical points
        ctx.translateBy(x: 0, y: CGFloat(pixelHeight))
        ctx.scaleBy(x: snapshot.pixelScale, y: -snapshot.pixelScale)

        draw(
            baseImage: snapshot.baseImage,
            logicalSize: snapshot.logicalSize,
            pixelScale: snapshot.pixelScale,
            annotations: snapshot.annotations,
            editingAnnotationID: nil,
            in: ctx
        )

        return ctx.makeImage()
    }

    public func encodeCGImage(_ cgImage: CGImage, pixelScale: CGFloat, format: ExportFormat, jpegQuality: CGFloat = 0.92) -> Data? {
        let data = NSMutableData()
        let uti: CFString = (format == .png) ? UTType.png.identifier as CFString : UTType.jpeg.identifier as CFString
        guard let dest = CGImageDestinationCreateWithData(data, uti, 1, nil) else { return nil }

        let dpi = 72.0 * Double(pixelScale)
        var props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi
        ]
        if format == .jpg {
            props[kCGImageDestinationLossyCompressionQuality] = jpegQuality
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    public func encodeData(snapshot: EditorSnapshot, format: ExportFormat, jpegQuality: CGFloat = 0.92) -> Data? {
        guard let cgImage = renderCGImage(snapshot: snapshot) else { return nil }
        return encodeCGImage(cgImage, pixelScale: snapshot.pixelScale, format: format, jpegQuality: jpegQuality)
    }

    public func renderNSImage(snapshot: EditorSnapshot) -> NSImage? {
        guard let cgImage = renderCGImage(snapshot: snapshot) else { return nil }
        return NSImage(cgImage: cgImage, size: snapshot.logicalSize)
    }
}
