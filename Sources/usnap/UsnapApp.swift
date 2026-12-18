import AppKit
import SwiftUI
import UniformTypeIdentifiers
import UsnapCore

@main
struct UsnapMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusBarController: StatusBarController!
    private let hotKeyManager = HotKeyManager()
    private var editorWindows: [EditorWindowController] = []
    private var preferencesWindow: NSWindow?
    private var onboardingWindow: NSWindow?

    private static let didCompleteOnboardingKey = "usnap.didCompleteOnboarding"

    func applicationDidFinishLaunching(_ notification: Notification) {
        EditorDocument.cleanupDragTempFiles()
        installMainMenu()

        statusBarController = StatusBarController()
        statusBarController.onCaptureArea = { [weak self] in self?.triggerCaptureArea() }
        statusBarController.onCaptureFullscreen = { [weak self] in self?.triggerCaptureFullscreen() }
        statusBarController.onOpenClipboard = { [weak self] in self?.openFromClipboard() }
        statusBarController.onOpenFile = { [weak self] in self?.openImageFilePanel() }
        statusBarController.onOpenDroppedImage = { [weak self] url in self?.openImageURL(url) }
        statusBarController.onOpenOnboarding = { [weak self] in self?.showOnboarding() }
        statusBarController.onCheckForUpdates = { UpdateService.shared.checkForUpdates(userInitiated: true) }
        statusBarController.onOpenPreferences = { [weak self] in self?.showPreferences() }
        statusBarController.onQuit = { NSApp.terminate(nil) }

        hotKeyManager.onAction = { [weak self] action in
            switch action {
            case .captureArea:
                self?.triggerCaptureArea()
            case .captureFullscreen:
                self?.triggerCaptureFullscreen()
            case .openClipboard:
                self?.openFromClipboard()
            }
        }
        hotKeyManager.registerDefaults()

        #if DEBUG
        // Optional self-screenshot export mode (debug-only so release binary stays tiny):
        // `FastSnap --render-ui-screenshots <outDir>`
        if let idx = CommandLine.arguments.firstIndex(of: "--render-ui-screenshots"),
           idx + 1 < CommandLine.arguments.count {
            let outDir = URL(fileURLWithPath: CommandLine.arguments[idx + 1], isDirectory: true)
            renderSelfScreenshots(to: outDir)
            return
        }
        #endif

        // Support launching from CLI with image paths: `open -a usnap shot.png` or `usnap shot.png`
        let cliPaths = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        for path in cliPaths {
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: url.path) {
                openImageURL(url)
            }
        }

        // Show compact onboarding on first launch or if Screen Recording permission is missing
        if cliPaths.isEmpty {
            let completed = UserDefaults.standard.bool(forKey: Self.didCompleteOnboardingKey)
            let hasPermission = CGPreflightScreenCaptureAccess()
            if !completed || !hasPermission {
                showOnboarding()
            }
            UpdateService.shared.checkSilentlyIfDue()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKeyManager.unregisterAll()
        EditorDocument.cleanupDragTempFiles()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            openImageURL(url)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let last = editorWindows.last {
            NSApp.activate(ignoringOtherApps: true)
            last.window?.makeKeyAndOrderFront(nil)
        } else {
            statusBarController.popUpMenu()
        }
        return true
    }

    // MARK: - Actions

    @objc func triggerCaptureArea() {
        if !CGPreflightScreenCaptureAccess() {
            showOnboarding()
            return
        }
        CaptureService.shared.captureArea { [weak self] doc in
            guard let doc else {
                if !CGPreflightScreenCaptureAccess() {
                    self?.showOnboarding()
                }
                return
            }
            self?.openEditor(for: doc)
        }
    }

    @objc func triggerCaptureFullscreen() {
        if !CGPreflightScreenCaptureAccess() {
            showOnboarding()
            return
        }
        CaptureService.shared.captureFullscreen { [weak self] doc in
            guard let doc else {
                if !CGPreflightScreenCaptureAccess() {
                    self?.showOnboarding()
                }
                return
            }
            self?.openEditor(for: doc)
        }
    }

    @objc func openFromClipboard() {
        if let doc = CaptureService.shared.loadFromClipboard() {
            openEditor(for: doc)
        } else {
            NSSound.beep()
        }
    }

    @objc func openImageFilePanel() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK {
            for url in panel.urls {
                openImageURL(url)
            }
        }
    }

    func openImageURL(_ url: URL) {
        guard let doc = EditorDocument.fromImageURL(url) else { return }
        openEditor(for: doc)
    }

    func openEditor(for document: EditorDocument) {
        let controller = EditorWindowController(
            document: document,
            onRequestNewCapture: { [weak self] in self?.triggerCaptureArea() },
            onRequestOpenFile: { [weak self] in self?.openImageFilePanel() },
            onOpenDroppedImage: { [weak self] url in self?.openImageURL(url) },
            onRequestPreferences: { [weak self] in self?.showPreferences() }
        )
        controller.onClose = { [weak self] closed in
            guard let self else { return }
            self.editorWindows.removeAll(where: { $0 === closed })
            // Reclaim GPU / CoreImage caches as soon as the last editor window closes!
            if self.editorWindows.isEmpty {
                AnnotationRenderer.shared.releaseCaches()
            }
        }

        // Cascade slightly if multiple editor windows are open
        if let prevFrame = editorWindows.last?.window?.frame, let win = controller.window {
            let shifted = NSPoint(x: prevFrame.origin.x + 24, y: prevFrame.origin.y - 24)
            win.setFrameOrigin(shifted)
        }

        editorWindows.append(controller)
        NSApp.activate(ignoringOtherApps: true)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async {
            controller.focusCanvas()
        }
    }

    @objc func showPreferences() {
        NSApp.activate(ignoringOtherApps: true)
        if let win = preferencesWindow {
            win.makeKeyAndOrderFront(nil)
            return
        }
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 645),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "usnap Settings"
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.appearance = NSAppearance(named: .darkAqua)
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.delegate = self
        let hosting = NSHostingView(rootView: PreferencesView())
        hosting.safeAreaRegions = []
        win.contentView = hosting
        win.center()
        preferencesWindow = win
        win.makeKeyAndOrderFront(nil)
    }

    @objc func showOnboarding() {
        NSApp.activate(ignoringOtherApps: true)
        if let win = onboardingWindow {
            win.makeKeyAndOrderFront(nil)
            return
        }
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 390),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Welcome to usnap"
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.appearance = NSAppearance(named: .darkAqua)
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.delegate = self

        let root = OnboardingView(
            onTakeFirstShot: { [weak self] in
                UserDefaults.standard.set(true, forKey: Self.didCompleteOnboardingKey)
                self?.onboardingWindow?.close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    if CGPreflightScreenCaptureAccess() {
                        self?.triggerCaptureArea()
                    } else {
                        _ = CGRequestScreenCaptureAccess()
                        self?.showOnboarding()
                    }
                }
            },
            onDone: { [weak self] in
                UserDefaults.standard.set(true, forKey: Self.didCompleteOnboardingKey)
                self?.onboardingWindow?.close()
            }
        )
        let hosting = NSHostingView(rootView: root)
        hosting.safeAreaRegions = []
        hosting.sizingOptions = [.intrinsicContentSize]
        win.contentView = hosting
        win.setContentSize(hosting.fittingSize)
        win.center()
        onboardingWindow = win
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if let win = notification.object as? NSWindow {
            if win === preferencesWindow {
                win.contentView = nil
                preferencesWindow = nil
            } else if win === onboardingWindow {
                win.contentView = nil
                onboardingWindow = nil
            }
        }
    }

    // MARK: - Minimal Standard Menu Bar (enables Cmd+X/C/V/A/W/O/Q in text fields & windows)

    private func installMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(showPreferences), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit usnap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File Menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        let capArea = NSMenuItem(title: "Capture Area / Window", action: #selector(triggerCaptureArea), keyEquivalent: "5")
        capArea.keyEquivalentModifierMask = [.command, .option]
        fileMenu.addItem(capArea)

        let capFull = NSMenuItem(title: "Capture Fullscreen", action: #selector(triggerCaptureFullscreen), keyEquivalent: "6")
        capFull.keyEquivalentModifierMask = [.command, .option]
        fileMenu.addItem(capFull)

        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Open Image…", action: #selector(openImageFilePanel), keyEquivalent: "o")
        fileMenu.addItem(withTitle: "Open from Clipboard", action: #selector(openFromClipboard), keyEquivalent: "v")
        fileMenu.items.last?.keyEquivalentModifierMask = [.command, .option]
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit Menu (essential so text fields support Cmd+C/V/X/A/Z natively)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    #if DEBUG
    // MARK: - Self-Screenshot Renderer (debug-only, stripped from release binary)

    private func renderSelfScreenshots(to outDir: URL) {
        UsnapRuntime.isSnapshotCapture = true
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let baseImage = Self.makeDemoCanvasImage(width: 1240, height: 760)
        let doc = EditorDocument(
            cgImage: baseImage,
            logicalSize: CGSize(width: 620, height: 380),
            pixelScale: 2.0,
            fileName: "usnap T3 Code 2026-12-18 14-30-00"
        )
        doc.activeTool = .arrow
        doc.activeColor = .monosnapRed
        doc.activeSize = 4.5

        // Add realistic live annotations
        doc.addAnnotation(Annotation(
            kind: .blur(rect: Rect2D(x: 274, y: 18, width: 88, height: 28), style: .pixelate),
            color: .monosnapBlue,
            size: 4.0
        ), select: false)
        doc.addAnnotation(Annotation(
            kind: .arrow(start: Point2D(228, 128), end: Point2D(172, 46)),
            color: .monosnapRed,
            size: 4.5
        ), select: false)
        doc.addAnnotation(Annotation(
            kind: .text(origin: Point2D(225, 222), text: "hello"),
            color: .monosnapBlue,
            size: 4.5
        ), select: false)
        doc.addAnnotation(Annotation(
            kind: .callout(
                start: Point2D(475, 178),
                end: Point2D(410, 56),
                text: "hello",
                textOrigin: Point2D(478, 206)
            ),
            color: .monosnapRed,
            size: 4.5
        ), select: false)
        doc.addAnnotation(Annotation(
            kind: .rectangle(rect: Rect2D(x: 34, y: 158, width: 158, height: 94)),
            color: .monosnapBlue,
            size: 3.5
        ), select: false)

        let controller = EditorWindowController(
            document: doc,
            onRequestNewCapture: {},
            onRequestOpenFile: {},
            onOpenDroppedImage: { _ in },
            onRequestPreferences: {}
        )
        guard let win = controller.window else {
            NSApp.terminate(nil)
            return
        }
        win.setFrame(NSRect(x: 120, y: 120, width: 920, height: 540), display: true)
        win.orderFrontRegardless()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            self.captureWindow(win, to: outDir.appendingPathComponent("usnap-editor.png"))

            // Second capture: Crop mode active
            doc.activeTool = .crop
            doc.pendingCropRect = CGRect(x: 42, y: 14, width: 520, height: 310)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self.captureWindow(win, to: outDir.appendingPathComponent("usnap-crop-mode.png"))
                win.close()

                // Third capture: Preferences window + Onboarding window
                self.showPreferences()
                self.showOnboarding()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    if let prefsWin = self.preferencesWindow {
                        self.captureWindow(prefsWin, to: outDir.appendingPathComponent("usnap-settings.png"))
                    }
                    if let onboardWin = self.onboardingWindow {
                        self.captureWindow(onboardWin, to: outDir.appendingPathComponent("usnap-onboarding.png"))
                    }
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private func captureWindow(_ window: NSWindow, to url: URL) {
        guard let rootView = window.contentView?.superview ?? window.contentView else { return }
        rootView.layoutSubtreeIfNeeded()
        let bounds = rootView.bounds
        let scale: CGFloat = 2.0
        let pxW = Int(round(bounds.width * scale))
        let pxH = Int(round(bounds.height * scale))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return }
        rep.size = bounds.size

        rootView.cacheDisplay(in: bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url, options: .atomic)
        }
    }

    private static func makeDemoCanvasImage(width: Int, height: Int) -> CGImage {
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

        // Clean macOS app UI mock screenshot
        ctx.setFillColor(CGColor(srgbRed: 0.99, green: 0.99, blue: 0.995, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Sidebar
        ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.965, blue: 0.975, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 470, height: height))
        ctx.setFillColor(CGColor(srgbRed: 0.88, green: 0.89, blue: 0.91, alpha: 1))
        ctx.fill(CGRect(x: 470, y: 0, width: 2, height: height))

        // Window dots
        for (i, x) in [38, 72, 106].enumerated() {
            let colors: [(CGFloat, CGFloat, CGFloat)] = [(0.92, 0.36, 0.34), (0.96, 0.74, 0.25), (0.35, 0.78, 0.36)]
            ctx.setFillColor(CGColor(srgbRed: colors[i].0, green: colors[i].1, blue: colors[i].2, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: x, y: height - 64, width: 20, height: 20))
        }

        // Purple project badge
        let badge = CGPath(roundedRect: CGRect(x: 506, y: height - 70, width: 32, height: 32), cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.setFillColor(CGColor(srgbRed: 0.45, green: 0.26, blue: 0.92, alpha: 1))
        ctx.addPath(badge)
        ctx.fillPath()

        // Text elements
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)

        let boldAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 30, weight: .bold),
            .foregroundColor: NSColor(srgbRed: 0.12, green: 0.12, blue: 0.15, alpha: 1)
        ]
        let regAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 30, weight: .regular),
            .foregroundColor: NSColor(srgbRed: 0.42, green: 0.44, blue: 0.48, alpha: 1)
        ]
        let smallAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 24, weight: .medium),
            .foregroundColor: NSColor(srgbRed: 0.48, green: 0.50, blue: 0.54, alpha: 1)
        ]
        let whiteF: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 20, weight: .bold),
            .foregroundColor: NSColor.white
        ]
        ("F" as NSString).draw(at: NSPoint(x: 516, y: height - 67), withAttributes: whiteF)
        ("T3" as NSString).draw(at: NSPoint(x: 206, y: height - 72), withAttributes: boldAttrs)
        ("Code" as NSString).draw(at: NSPoint(x: 254, y: height - 72), withAttributes: regAttrs)
        ("usnap   /   New thread" as NSString).draw(at: NSPoint(x: 552, y: height - 72), withAttributes: boldAttrs)
        ("Search projects…" as NSString).draw(at: NSPoint(x: 52, y: height - 156), withAttributes: smallAttrs)
        ("Quick Notes" as NSString).draw(at: NSPoint(x: 92, y: height - 384), withAttributes: boldAttrs)
        ("Ready to annotate" as NSString).draw(at: NSPoint(x: 92, y: height - 428), withAttributes: smallAttrs)
        NSGraphicsContext.restoreGraphicsState()

        return ctx.makeImage()!
    }
    #endif
}
