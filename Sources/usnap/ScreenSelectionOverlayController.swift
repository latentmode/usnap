import AppKit
import CoreGraphics
import Foundation

/// Ultra-lightweight, zero-idle-RAM multi-monitor selection overlay that draws a crisp
/// live selection square/rectangle with corner brackets and dimensions badge on screen.
final class ScreenSelectionOverlayController {
    private var windows: [CaptureOverlayWindow] = []
    private var keyMonitor: Any?
    private var completion: ((CGRect?) -> Void)?

    func beginSelection(completion: @escaping (CGRect?) -> Void) {
        self.completion = completion
        cleanupWindows()

        // Allow Escape from any screen even if focus shifts
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Esc
                self?.finish(with: nil)
                return nil
            }
            return event
        }

        let mouseLoc = NSEvent.mouseLocation
        var activeWin: CaptureOverlayWindow?

        for screen in NSScreen.screens {
            let win = CaptureOverlayWindow(screen: screen)
            let view = CaptureSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size), screen: screen)
            view.onComplete = { [weak self] globalAppKitRect in
                self?.finish(with: globalAppKitRect)
            }
            view.onCancel = { [weak self] in
                self?.finish(with: nil)
            }
            win.contentView = view
            win.orderFrontRegardless()
            if screen.frame.contains(mouseLoc) {
                activeWin = win
            }
            windows.append(win)
        }

        NSApp.activate(ignoringOtherApps: true)
        (activeWin ?? windows.first)?.makeKeyAndOrderFront(nil)
        NSCursor.crosshair.push()
    }

    private func finish(with globalAppKitRect: CGRect?) {
        guard let cb = completion else { return }
        completion = nil

        NSCursor.pop()
        cleanupWindows()

        // Ensure WindowServer removes the overlay before screencapture reads pixels
        CATransaction.flush()

        guard let rect = globalAppKitRect, rect.width >= 4, rect.height >= 4 else {
            cb(nil)
            return
        }

        // Convert AppKit global screen coordinates (bottom-left primary origin)
        // to CoreGraphics / screencapture -R coordinates (top-left primary origin)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? rect.maxY
        let cgRect = CGRect(
            x: round(rect.minX),
            y: round(primaryHeight - rect.maxY),
            width: max(1, round(rect.width)),
            height: max(1, round(rect.height))
        )

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) {
            cb(cgRect)
        }
    }

    private func cleanupWindows() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        for win in windows {
            win.orderOut(nil)
            win.contentView = nil
        }
        windows.removeAll(keepingCapacity: false)
    }

    deinit {
        cleanupWindows()
    }
}

private final class CaptureOverlayWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.setFrame(screen.frame, display: false)
        self.level = .screenSaver
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.ignoresMouseEvents = false
        self.acceptsMouseMovedEvents = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        self.isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class CaptureSelectionView: NSView {
    let screen: NSScreen
    var onComplete: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?

    private var cursorPoint: CGPoint?
    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint?
    private var isShiftHeld: Bool = false
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(frame: NSRect, screen: NSScreen) {
        self.screen = screen
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    private var selectionRect: CGRect? {
        guard let start = dragStart, let current = dragCurrent else { return nil }
        var end = current
        if isShiftHeld {
            let dx = end.x - start.x
            let dy = end.y - start.y
            let side = max(abs(dx), abs(dy))
            end = CGPoint(
                x: start.x + (dx >= 0 ? side : -side),
                y: start.y + (dy >= 0 ? side : -side)
            )
        }
        return CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        ).intersection(bounds)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        if let sel = selectionRect, sel.width >= 2 || sel.height >= 2 {
            // 1. Smooth dimmed scrim everywhere OUTSIDE the drawn selection square
            ctx.saveGState()
            let scrimPath = CGMutablePath()
            scrimPath.addRect(bounds)
            scrimPath.addRect(sel)
            ctx.addPath(scrimPath)
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.36))
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()

            // 2. Crisp dual-contrast selection square border (visible on both dark & white screens!)
            ctx.saveGState()
            // Subtle dark outer halo for contrast on white pages
            ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.55))
            ctx.setLineWidth(3.0)
            ctx.stroke(sel)

            // Crisp luminous white-gold inner line
            ctx.setStrokeColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.96))
            ctx.setLineWidth(1.5)
            ctx.stroke(sel)
            ctx.restoreGState()

            // 3. Precision Solar-Amber L-shaped viewfinder corner brackets
            drawCornerBrackets(around: sel, in: ctx)

            // 4. Live Liquid-Glass style dimensions pill (W × H)
            let scale = screen.backingScaleFactor
            let wPt = Int(round(sel.width))
            let hPt = Int(round(sel.height))
            let text = scale > 1.5
                ? "\(wPt) × \(hPt)  (\(Int(round(sel.width * scale)))×\(Int(round(sel.height * scale)))px)"
                : "\(wPt) × \(hPt)"
            drawHUDLabel(
                text,
                anchor: CGPoint(x: sel.midX, y: sel.maxY + 18),
                fallbackY: max(22, sel.minY - 18),
                in: ctx
            )
        } else {
            // Pre-drag state: subtle veil + precision crosshair guides following cursor
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.14))
            ctx.fill(bounds)

            if let pt = cursorPoint {
                ctx.saveGState()
                ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.35))
                ctx.setLineWidth(0.75)
                ctx.move(to: CGPoint(x: pt.x, y: 0))
                ctx.addLine(to: CGPoint(x: pt.x, y: bounds.height))
                ctx.move(to: CGPoint(x: 0, y: pt.y))
                ctx.addLine(to: CGPoint(x: bounds.width, y: pt.y))
                ctx.strokePath()
                ctx.restoreGState()

                drawHUDLabel(
                    "Drag to snap · Shift square · Esc cancel",
                    anchor: CGPoint(x: min(bounds.width - 140, max(140, pt.x + 12)), y: min(bounds.height - 26, pt.y + 28)),
                    fallbackY: max(24, pt.y - 24),
                    in: ctx
                )
            }
        }
    }

    private func drawCornerBrackets(around rect: CGRect, in ctx: CGContext) {
        let arm = min(14.0, min(rect.width, rect.height) * 0.35)
        guard arm >= 4 else { return }

        ctx.saveGState()
        ctx.setStrokeColor(CGColor(srgbRed: 1.0, green: 0.64, blue: 0.15, alpha: 1.0))
        ctx.setLineWidth(2.6)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let minX = rect.minX, maxX = rect.maxX
        let minY = rect.minY, maxY = rect.maxY

        // Top-left
        ctx.move(to: CGPoint(x: minX, y: minY + arm))
        ctx.addLine(to: CGPoint(x: minX, y: minY))
        ctx.addLine(to: CGPoint(x: minX + arm, y: minY))
        // Top-right
        ctx.move(to: CGPoint(x: maxX - arm, y: minY))
        ctx.addLine(to: CGPoint(x: maxX, y: minY))
        ctx.addLine(to: CGPoint(x: maxX, y: minY + arm))
        // Bottom-right
        ctx.move(to: CGPoint(x: maxX, y: maxY - arm))
        ctx.addLine(to: CGPoint(x: maxX, y: maxY))
        ctx.addLine(to: CGPoint(x: maxX - arm, y: maxY))
        // Bottom-left
        ctx.move(to: CGPoint(x: minX + arm, y: maxY))
        ctx.addLine(to: CGPoint(x: minX, y: maxY))
        ctx.addLine(to: CGPoint(x: minX, y: maxY - arm))

        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawHUDLabel(_ text: String, anchor: CGPoint, fallbackY: CGFloat, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let sz = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 11
        let pillW = sz.width + padX * 2
        let pillH: CGFloat = 24

        let yCenter = (anchor.y + pillH * 0.5 < bounds.height - 8) ? anchor.y : fallbackY
        let xCenter = min(bounds.width - pillW * 0.5 - 8, max(pillW * 0.5 + 8, anchor.x))
        let pillRect = CGRect(x: xCenter - pillW * 0.5, y: yCenter - pillH * 0.5, width: pillW, height: pillH)
        let path = CGPath(roundedRect: pillRect, cornerWidth: pillH * 0.5, cornerHeight: pillH * 0.5, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 10, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45))
        ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 0.84))
        ctx.addPath(path)
        ctx.fillPath()

        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.22))
        ctx.setLineWidth(0.9)
        ctx.addPath(path)
        ctx.strokePath()

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (text as NSString).draw(
            at: CGPoint(x: pillRect.minX + padX, y: pillRect.minY + (pillH - sz.height) * 0.5 - 0.5),
            withAttributes: attrs
        )
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    // MARK: - Input Events

    override func mouseMoved(with event: NSEvent) {
        cursorPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        if dragStart == nil {
            cursorPoint = nil
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        dragStart = pt
        dragCurrent = pt
        isShiftHeld = event.modifierFlags.contains(.shift)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        dragCurrent = convert(event.locationInWindow, from: nil)
        isShiftHeld = event.modifierFlags.contains(.shift)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        dragCurrent = convert(event.locationInWindow, from: nil)
        isShiftHeld = event.modifierFlags.contains(.shift)
        guard let localRect = selectionRect, localRect.width >= 4, localRect.height >= 4 else {
            onCancel?()
            return
        }

        // Convert flipped local rect -> AppKit global screen rect (bottom-left origin)
        let screenFrame = screen.frame
        let globalRect = CGRect(
            x: screenFrame.minX + localRect.minX,
            y: screenFrame.maxY - localRect.maxY,
            width: localRect.width,
            height: localRect.height
        )
        onComplete?(globalRect)
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel?()
        }
    }
}
