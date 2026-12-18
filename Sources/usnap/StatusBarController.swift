import AppKit
import Foundation

final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private var dropOverlay: StatusItemDropView?

    var onCaptureArea: (() -> Void)?
    var onCaptureFullscreen: (() -> Void)?
    var onOpenClipboard: (() -> Void)?
    var onOpenFile: (() -> Void)?
    var onOpenDroppedImage: ((URL) -> Void)?
    var onOpenOnboarding: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onOpenPreferences: (() -> Void)?
    var onQuit: (() -> Void)?

    override init() {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        configureButton()
        buildMenu()
    }

    private func configureButton() {
        guard let button = statusItem.button else { return }
        button.image = Self.makeFlashMenuBarIcon()
        button.toolTip = "usnap — Click to capture or drop an image"

        // Allow dropping an image file straight onto the menu bar icon!
        let overlay = StatusItemDropView(frame: button.bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.onDropImageURL = { [weak self] url in
            self?.onOpenDroppedImage?(url)
        }
        button.addSubview(overlay)
        self.dropOverlay = overlay
    }

    /// Draws a crisp 18×18pt monochrome macOS template icon matching the Flash.svg split-circle bolt.
    private static func makeFlashMenuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            // Map Flash.svg's 1024×1024 coordinate space cleanly into 18×18pt with comfortable optical inset
            let inset: CGFloat = 1.2
            let scale = (rect.width - inset * 2) / 760.0
            let ox = inset - 132.0 * scale
            let oy = inset - 132.0 * scale

            ctx.saveGState()
            ctx.translateBy(x: ox, y: oy)
            ctx.scaleBy(x: scale, y: scale)
            ctx.setFillColor(NSColor.black.cgColor)

            // Exact Flash.svg upper-left & lower-right circle halves split by lightning bolt
            let p1 = CGMutablePath()
            p1.move(to: CGPoint(x: 704, y: 207.47))
            p1.addArc(center: CGPoint(x: 512, y: 512), radius: 360, startAngle: atan2(207.47 - 512, 704 - 512), endAngle: atan2(844.50 - 512, 374 - 512), clockwise: false)
            p1.addLine(to: CGPoint(x: 320, y: 872))
            p1.addLine(to: CGPoint(x: 748, y: 452))
            p1.addLine(to: CGPoint(x: 546, y: 452))
            p1.closeSubpath()

            let p2 = CGMutablePath()
            p2.move(to: CGPoint(x: 320, y: 816.53))
            p2.addArc(center: CGPoint(x: 512, y: 512), radius: 360, startAngle: atan2(816.53 - 512, 320 - 512), endAngle: atan2(179.50 - 512, 650 - 512), clockwise: false)
            p2.addLine(to: CGPoint(x: 704, y: 152))
            p2.addLine(to: CGPoint(x: 276, y: 572))
            p2.addLine(to: CGPoint(x: 478, y: 572))
            p2.closeSubpath()

            ctx.addPath(p1)
            ctx.addPath(p2)
            ctx.fillPath()
            ctx.restoreGState()
            return true
        }
        img.isTemplate = true
        return img
    }

    private func buildMenu() {
        menu.autoenablesItems = false

        let areaItem = NSMenuItem(title: "Capture Area / Window", action: #selector(handleCaptureArea), keyEquivalent: "5")
        areaItem.keyEquivalentModifierMask = [.command, .option]
        areaItem.target = self
        menu.addItem(areaItem)

        let fullItem = NSMenuItem(title: "Capture Fullscreen", action: #selector(handleCaptureFullscreen), keyEquivalent: "6")
        fullItem.keyEquivalentModifierMask = [.command, .option]
        fullItem.target = self
        menu.addItem(fullItem)

        menu.addItem(.separator())

        let clipItem = NSMenuItem(title: "Open from Clipboard", action: #selector(handleOpenClipboard), keyEquivalent: "v")
        clipItem.keyEquivalentModifierMask = [.command, .option]
        clipItem.target = self
        menu.addItem(clipItem)

        let fileItem = NSMenuItem(title: "Open Image File…", action: #selector(handleOpenFile), keyEquivalent: "o")
        fileItem.keyEquivalentModifierMask = [.command]
        fileItem.target = self
        menu.addItem(fileItem)

        menu.addItem(.separator())

        let setupItem = NSMenuItem(title: "Permissions & Setup…", action: #selector(handleOnboarding), keyEquivalent: "")
        setupItem.target = self
        menu.addItem(setupItem)

        let updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(handleCheckForUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        let prefsItem = NSMenuItem(title: "Settings…", action: #selector(handlePreferences), keyEquivalent: ",")
        prefsItem.keyEquivalentModifierMask = [.command]
        prefsItem.target = self
        menu.addItem(prefsItem)

        let quitItem = NSMenuItem(title: "Quit usnap", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    func popUpMenu() {
        statusItem.button?.performClick(nil)
    }

    @objc private func handleCaptureArea() { onCaptureArea?() }
    @objc private func handleCaptureFullscreen() { onCaptureFullscreen?() }
    @objc private func handleOpenClipboard() { onOpenClipboard?() }
    @objc private func handleOpenFile() { onOpenFile?() }
    @objc private func handleOnboarding() { onOpenOnboarding?() }
    @objc private func handleCheckForUpdates() { onCheckForUpdates?() }
    @objc private func handlePreferences() { onOpenPreferences?() }
    @objc private func handleQuit() { onQuit?() }
}

private final class StatusItemDropView: NSView {
    var onDropImageURL: ((URL) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // Pass normal clicks right through to the NSStatusBarButton!
    override func hitTest(_ point: NSPoint) -> NSView? {
        return nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return imageURL(from: sender) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = imageURL(from: sender) else { return false }
        onDropImageURL?(url)
        return true
    }

    private func imageURL(from info: NSDraggingInfo) -> URL? {
        guard let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL] else { return nil }
        let exts: Set<String> = ["png", "jpg", "jpeg", "tiff", "tif", "heic", "webp", "bmp", "gif"]
        return urls.first(where: { exts.contains($0.pathExtension.lowercased()) })
    }
}
