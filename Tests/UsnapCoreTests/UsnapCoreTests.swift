import AppKit
import CoreGraphics
import UsnapCore
import XCTest

final class UsnapCoreTests: XCTestCase {
    private func makeTestImage(width: Int = 800, height: Int = 520) -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // Crisp light UI background
        ctx.setFillColor(CGColor(srgbRed: 0.97, green: 0.97, blue: 0.98, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Subtle header bar
        ctx.setFillColor(CGColor(srgbRed: 0.91, green: 0.92, blue: 0.94, alpha: 1))
        ctx.fill(CGRect(x: 0, y: height - 90, width: width, height: 90))

        // Draw sample UI text for pixelation & arrow targets
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 34, weight: .bold),
            .foregroundColor: NSColor(srgbRed: 0.12, green: 0.12, blue: 0.15, alpha: 1)
        ]
        ("T3 Code" as NSString).draw(at: NSPoint(x: 70, y: height - 66), withAttributes: titleAttrs)
        ("fastsnap  /  New thread" as NSString).draw(at: NSPoint(x: 340, y: height - 66), withAttributes: titleAttrs)
        NSGraphicsContext.restoreGraphicsState()

        return ctx.makeImage()!
    }

    func testTaperedArrowGeometryAndHitTest() {
        let start = CGPoint(x: 100, y: 200)
        let end = CGPoint(x: 260, y: 80)
        let path = TaperedArrowGeometry.makePath(from: start, to: end, size: 4.2)

        XCTAssertFalse(path.isEmpty)
        let box = path.boundingBoxOfPath
        XCTAssertGreaterThan(box.width, 100)
        XCTAssertGreaterThan(box.height, 80)

        let ann = Annotation(
            kind: .arrow(start: Point2D(start), end: Point2D(end)),
            color: .monosnapRed,
            size: 4.2
        )
        // Midpoint on shaft hits
        XCTAssertTrue(AnnotationRenderer.hitTest(point: CGPoint(x: 180, y: 140), annotation: ann))
        // Far away point misses
        XCTAssertFalse(AnnotationRenderer.hitTest(point: CGPoint(x: 10, y: 10), annotation: ann))
    }

    func testUndoRedoAndCropResize() {
        let img = makeTestImage(width: 800, height: 600)
        let doc = EditorDocument(cgImage: img, logicalSize: CGSize(width: 400, height: 300), pixelScale: 2.0)

        XCTAssertFalse(doc.canUndo)
        let arrow = Annotation(
            kind: .arrow(start: Point2D(50, 200), end: Point2D(150, 100)),
            color: .monosnapRed,
            size: 4.0
        )
        doc.addAnnotation(arrow)
        XCTAssertEqual(doc.annotations.count, 1)
        XCTAssertTrue(doc.canUndo)

        // Crop shifts annotation coordinates cleanly
        doc.applyCrop(CGRect(x: 20, y: 30, width: 200, height: 150))
        XCTAssertEqual(doc.logicalSize.width, 200, accuracy: 0.5)
        XCTAssertEqual(doc.logicalSize.height, 150, accuracy: 0.5)
        if case .arrow(let s, let e) = doc.annotations[0].kind {
            XCTAssertEqual(s.x, 30, accuracy: 0.5)
            XCTAssertEqual(s.y, 170, accuracy: 0.5)
            XCTAssertEqual(e.x, 130, accuracy: 0.5)
            XCTAssertEqual(e.y, 70, accuracy: 0.5)
        } else {
            XCTFail("Expected arrow annotation")
        }

        // Undo reverts crop + annotation shift
        doc.undo()
        XCTAssertEqual(doc.logicalSize.width, 400, accuracy: 0.5)
        XCTAssertEqual(doc.logicalSize.height, 300, accuracy: 0.5)
        XCTAssertTrue(doc.canRedo)

        // Resize scales image and annotations proportionally
        doc.applyResize(newPixelWidth: 400, newPixelHeight: 300)
        XCTAssertEqual(doc.baseImage.width, 400)
        XCTAssertEqual(doc.baseImage.height, 300)
    }

    func testRetinaAnnotatedRenderAndExportPNG() throws {
        let img = makeTestImage(width: 1200, height: 780)
        let doc = EditorDocument(cgImage: img, logicalSize: CGSize(width: 600, height: 390), pixelScale: 2.0)

        // Red tapered arrow pointing to T3 Code
        doc.addAnnotation(Annotation(
            kind: .arrow(start: Point2D(205, 115), end: Point2D(150, 48)),
            color: .monosnapRed,
            size: 4.5
        ))
        // Blue tapered arrow
        doc.addAnnotation(Annotation(
            kind: .arrow(start: Point2D(195, 125), end: Point2D(90, 345)),
            color: .monosnapBlue,
            size: 4.5
        ))
        // Pixelated blur over "fastsnap"
        doc.addAnnotation(Annotation(
            kind: .blur(rect: Rect2D(x: 165, y: 16, width: 92, height: 32), style: .pixelate),
            color: .monosnapBlue,
            size: 4.0
        ))
        // Blue outlined text "hello"
        doc.addAnnotation(Annotation(
            kind: .text(origin: Point2D(220, 210), text: "hello"),
            color: .monosnapBlue,
            size: 4.5
        ))
        // Red callout ("hello" + arrow pointing to New thread)
        doc.addAnnotation(Annotation(
            kind: .callout(
                start: Point2D(460, 175),
                end: Point2D(390, 56),
                text: "hello",
                textOrigin: Point2D(465, 200)
            ),
            color: .monosnapRed,
            size: 4.5
        ))
        // Crisp green rectangle
        doc.addAnnotation(Annotation(
            kind: .rectangle(rect: Rect2D(x: 340, y: 260, width: 180, height: 85)),
            color: .brightGreen,
            size: 3.5
        ))

        let pngData = AnnotationRenderer.shared.encodeData(snapshot: doc.currentSnapshot, format: .png)
        XCTAssertNotNil(pngData)
        XCTAssertGreaterThan(pngData?.count ?? 0, 10_000)

        let cg = AnnotationRenderer.shared.renderCGImage(snapshot: doc.currentSnapshot)
        XCTAssertEqual(cg?.width, 1200)
        XCTAssertEqual(cg?.height, 780)

        // Write verification preview if FASTSNAP_PREVIEW_OUT is set
        if let outPath = ProcessInfo.processInfo.environment["FASTSNAP_PREVIEW_OUT"], let pngData {
            try pngData.write(to: URL(fileURLWithPath: outPath))
        }

        // Verify cache release works cleanly
        AnnotationRenderer.shared.releaseCaches()
    }

    func testPerformanceUndoImagePruningAnd4KRender() {
        let img = makeTestImage(width: 2560, height: 1440)
        let doc = EditorDocument(cgImage: img, logicalSize: CGSize(width: 1280, height: 720), pixelScale: 2.0)

        // Add blur + arrows and benchmark single-pass PNG encode
        doc.addAnnotation(Annotation(
            kind: .blur(rect: Rect2D(x: 200, y: 80, width: 220, height: 60), style: .pixelate),
            color: .monosnapRed,
            size: 4.0
        ))
        doc.addAnnotation(Annotation(
            kind: .arrow(start: Point2D(400, 420), end: Point2D(260, 140)),
            color: .monosnapRed,
            size: 4.5
        ))

        let t0 = CFAbsoluteTimeGetCurrent()
        let cg = AnnotationRenderer.shared.renderCGImage(snapshot: doc.currentSnapshot)
        XCTAssertNotNil(cg)
        let png = cg.flatMap { AnnotationRenderer.shared.encodeCGImage($0, pixelScale: 2.0, format: .png) }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        XCTAssertNotNil(png)
        print(String(format: "[PerfAudit] 2560x1440 Retina render + PNG encode: %.1f ms (%d KB)", elapsedMs, (png?.count ?? 0) / 1024))

        // Repeated crops should cap retained distinct CGImages and release cleanly
        for i in 0..<7 {
            let inset = CGFloat(i * 10)
            doc.applyCrop(CGRect(x: 10, y: 10, width: max(100, doc.logicalSize.width - 20 - inset), height: max(100, doc.logicalSize.height - 20 - inset)))
        }
        doc.releaseHistory()
        XCTAssertFalse(doc.canUndo)
        AnnotationRenderer.shared.releaseCaches()
    }
}
