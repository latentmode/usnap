import AppKit
import SwiftUI
import UsnapCore

struct EditorView: View {
    @ObservedObject var document: EditorDocument
    let onNewCapture: () -> Void
    let onSaveAs: () -> Void
    let onOpenFile: () -> Void
    let onOpenDroppedImage: (URL) -> Void
    let onOpenPreferences: () -> Void
    let onCanvasReady: (AnnotationCanvasView) -> Void

    @State private var showColorPopover = false
    @State private var showResizePopover = false
    @State private var resizeWidthText = ""
    @State private var resizeHeightText = ""
    @State private var lockAspectRatio = true
    @State private var hoveredTool: ToolType? = nil
    @State private var hoveredTopID: String? = nil

    private let accentBlue = Color.accentColor
    private let brandLime = Color(red: 232.0 / 255.0, green: 250.0 / 255.0, blue: 12.0 / 255.0)

    var body: some View {
        AnnotationCanvasRepresentable(
            document: document,
            onOpenDroppedImage: onOpenDroppedImage,
            onCanvasReady: onCanvasReady
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            VStack(spacing: 10) {
                topLiquidToolbar
                    .padding(.top, 10)
                    .padding(.horizontal, 12)

                if document.activeTool == .crop {
                    cropBanner
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                if document.activeTool == .blur {
                    blurModeBanner
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                if let message = document.toastMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(brandLime)
                        Text(message)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .modifier(LiquidGlassCapsule(tint: nil))
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(.snappy(duration: 0.2), value: document.activeTool)
            .animation(.snappy(duration: 0.2), value: document.toastMessage)
        }
        .overlay(alignment: .bottom) {
            bottomLiquidDock
                .padding(.bottom, 14)
                .padding(.horizontal, 14)
        }
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(.dark)
    }

    // MARK: - Top Floating Native macOS Liquid Glass Toolbar

    private var topLiquidToolbar: some View {
        HStack(spacing: 8) {
            // Breathing room for macOS traffic light window controls
            Spacer().frame(width: 68)

            // Left glass capsule: Undo / Redo + New Capture
            HStack(spacing: 2) {
                topIconButton(systemName: "arrow.uturn.backward", disabled: !document.canUndo, tooltip: "Undo (⌘Z)") {
                    document.undo()
                }
                topIconButton(systemName: "arrow.uturn.forward", disabled: !document.canRedo, tooltip: "Redo (⇧⌘Z)") {
                    document.redo()
                }
                glassHairlineDivider
                topIconButton(systemName: "camera.viewfinder", disabled: false, tooltip: "Capture Area (⌥⌘5)") {
                    onNewCapture()
                }
            }
            .padding(.horizontal, 5)
            .frame(height: 34)
            .modifier(LiquidGlassCapsule(tint: nil))

            Spacer(minLength: 6)

            // Center glass capsule: Filename + Zoom + Format
            HStack(spacing: 6) {
                TextField("Filename", text: $document.fileName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.94))
                    .multilineTextAlignment(.center)
                    .frame(minWidth: 205, maxWidth: 320)

                Button {
                    if document.isAutoFit {
                        document.isAutoFit = false
                        document.zoomScale = 1.0
                    } else {
                        document.isAutoFit = true
                    }
                } label: {
                    Text(document.isAutoFit ? "Fit" : "\(Int(round(document.zoomScale * 100)))%")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.78))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(hoveredTopID == "zoom" ? 0.16 : 0.08)))
                }
                .buttonStyle(.plain)
                .onHover { hoveredTopID = $0 ? "zoom" : (hoveredTopID == "zoom" ? nil : hoveredTopID) }
                .help("Toggle Zoom Fit / 100% (⌘0 / ⌘1)")

                Button {
                    document.exportFormat = (document.exportFormat == .png) ? .jpg : .png
                } label: {
                    Text(document.exportFormat.label)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.92))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(hoveredTopID == "fmt" ? 0.18 : 0.11)))
                }
                .buttonStyle(.plain)
                .onHover { hoveredTopID = $0 ? "fmt" : (hoveredTopID == "fmt" ? nil : hoveredTopID) }
                .help("Toggle output format (.png / .jpg)")
            }
            .padding(.leading, 14)
            .padding(.trailing, 5)
            .frame(height: 34)
            .modifier(LiquidGlassCapsule(tint: nil))

            Spacer(minLength: 6)

            // Right native macOS action buttons: Save, Copy, centered Overflow Menu
            GlassGroupContainer(spacing: 8) {
                HStack(spacing: 8) {
                    NativeGlassActionButton(
                        title: "Save",
                        systemImage: "square.and.arrow.down",
                        prominent: false,
                        tooltip: "Quick Save (⌘S)"
                    ) {
                        _ = document.saveToDefaultDirectory()
                    }

                    NativeGlassActionButton(
                        title: "Copy",
                        systemImage: "doc.on.doc",
                        prominent: true,
                        tooltip: "Copy annotated screenshot to clipboard (⌘C)"
                    ) {
                        _ = document.copyToClipboard()
                    }

                    // Dead-centered native ellipsis menu button (avoids SwiftUI Menu / NSPopUpButton left-shift!)
                    NativeOverflowMenuButton(
                        canClear: !document.annotations.isEmpty,
                        lastSavedURL: document.lastSavedURL,
                        onSaveAs: onSaveAs,
                        onOpenFile: onOpenFile,
                        onZoomFit: { document.isAutoFit = true },
                        onZoomActual: {
                            document.isAutoFit = false
                            document.zoomScale = 1.0
                        },
                        onClearAll: { document.clearAllAnnotations() },
                        onOpenPreferences: onOpenPreferences
                    )
                    .frame(width: 34, height: 34)
                    .modifier(LiquidGlassCircle(tint: nil, interactive: true))
                    .help("More actions")
                }
            }
        }
    }

    private func topIconButton(
        systemName: String,
        disabled: Bool,
        tooltip: String,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredTopID == systemName && !disabled
        return Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(disabled ? .white.opacity(0.28) : .white.opacity(isHovered ? 1.0 : 0.90))
                .frame(width: 28, height: 26)
                .background(Circle().fill(Color.white.opacity(isHovered ? 0.14 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { over in
            hoveredTopID = over ? systemName : (hoveredTopID == systemName ? nil : hoveredTopID)
        }
        .help(tooltip)
    }

    // MARK: - Bottom Floating Native Liquid Glass Dock

    private var bottomLiquidDock: some View {
        GlassGroupContainer(spacing: 10) {
            HStack(spacing: 10) {
                // Capsule 1: Color Well + Native macOS Slider
                HStack(spacing: 10) {
                    Button {
                        showColorPopover.toggle()
                    } label: {
                        Circle()
                            .fill(Color(nsColor: document.activeColor.nsColor))
                            .frame(width: 22, height: 22)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white.opacity(0.75), lineWidth: 2)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Annotation Color")
                    .popover(isPresented: $showColorPopover, arrowEdge: .top) {
                        colorPickerPopover
                    }

                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.white.opacity(0.5))
                            .frame(width: 4.5, height: 4.5)

                        Slider(
                            value: Binding(
                                get: { Double(document.activeSize) },
                                set: { document.setSize(CGFloat($0), recordUndo: false, persistPreference: false) }
                            ),
                            in: 1.0...10.0,
                            onEditingChanged: { editing in
                                if !editing {
                                    document.setSize(document.activeSize, recordUndo: false, persistPreference: true)
                                }
                            }
                        )
                        .controlSize(.small)
                        .tint(accentBlue)
                        .frame(width: 78)

                        Circle()
                            .fill(Color.white.opacity(0.55))
                            .frame(width: 10, height: 10)
                    }
                    .help("Stroke Thickness / Text Size / Blur Scale")
                }
                .padding(.horizontal, 12)
                .frame(height: 42)
                .modifier(LiquidGlassCapsule(tint: nil))

                // Capsule 2: Concentrically Aligned Tool Dock (zero clipped edge lines!)
                HStack(spacing: 3) {
                    toolCircleButton(.arrow, customIcon: AnyView(TaperedArrowToolIcon()))
                    toolCircleButton(.rectangle, systemName: "rectangle")
                    toolCircleButton(.line, systemName: "line.diagonal")
                    toolCircleButton(.ellipse, systemName: "oval")
                    toolCircleButton(.freehand, systemName: "pencil")

                    glassHairlineDivider

                    toolCircleButton(.text, customIcon: AnyView(
                        Text("Aa")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundColor(.white)
                    ))
                    toolCircleButton(.callout, customIcon: AnyView(CalloutToolIcon()))

                    glassHairlineDivider

                    toolCircleButton(.blur, systemName: "drop.fill")
                    toolCircleButton(.crop, systemName: "crop")

                    Button {
                        resizeWidthText = "\(document.baseImage.width)"
                        resizeHeightText = "\(document.baseImage.height)"
                        showResizePopover.toggle()
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(.white.opacity(0.92))
                            .frame(width: 32, height: 32)
                            .background(
                                Circle().fill(showResizePopover ? accentBlue : Color.clear)
                            )
                            .clipShape(Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Resize Image")
                    .popover(isPresented: $showResizePopover, arrowEdge: .top) {
                        resizePopover
                    }
                }
                .padding(.horizontal, 5)
                .frame(height: 42)
                .modifier(LiquidGlassCapsule(tint: nil))

                // Capsule 3: Circular Draggable Export Button
                DraggableExportIconView(document: document)
                    .frame(width: 42, height: 42)
                    .modifier(LiquidGlassCircle(tint: accentBlue, interactive: true))
                    .help("Drag annotated image directly into any app or folder")
            }
        }
    }

    private var glassHairlineDivider: some View {
        Capsule()
            .fill(Color.white.opacity(0.16))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 4)
    }

    private func toolCircleButton(_ tool: ToolType, systemName: String? = nil, customIcon: AnyView? = nil) -> some View {
        let isActive = document.activeTool == tool
        let isHovered = hoveredTool == tool && !isActive
        return Button {
            withAnimation(.snappy(duration: 0.15)) {
                document.activeTool = tool
            }
        } label: {
            Group {
                if let customIcon {
                    customIcon
                } else if let systemName {
                    Image(systemName: systemName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(isActive ? 1.0 : (isHovered ? 0.98 : 0.86)))
                }
            }
            .frame(width: 32, height: 32)
            .background(
                Circle()
                    .fill(
                        isActive
                            ? accentBlue
                            : Color.white.opacity(isHovered ? 0.14 : 0)
                    )
            )
            .clipShape(Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { over in
            hoveredTool = over ? tool : (hoveredTool == tool ? nil : hoveredTool)
        }
        .help("\(tool.displayName) (\(tool.shortcutHint))")
    }

    // MARK: - Floating Liquid Glass Banners & Popovers

    private var cropBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "crop")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.white.opacity(0.75))
            Text("Drag handles to crop")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white.opacity(0.88))

            Button("Apply (↩)") {
                if let r = document.pendingCropRect {
                    document.applyCrop(r)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button("Cancel") {
                document.cancelCrop()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .modifier(LiquidGlassCapsule(tint: nil))
    }

    private var blurModeBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "drop.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(accentBlue)

            Picker("", selection: Binding(
                get: { document.blurStyle },
                set: { document.setBlurStyle($0) }
            )) {
                Text("Pixelate").tag(BlurStyle.pixelate)
                Text("Gaussian Blur").tag(BlurStyle.gaussian)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 175)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .modifier(LiquidGlassCapsule(tint: nil))
    }

    private var colorPickerPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Annotation Color")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 9), count: 5), spacing: 9) {
                ForEach(ColorRGBA.presets, id: \.self) { preset in
                    let isSelected = preset == document.activeColor
                    Button {
                        document.setColor(preset)
                        showColorPopover = false
                    } label: {
                        Circle()
                            .fill(Color(nsColor: preset.nsColor))
                            .frame(width: 24, height: 24)
                            .overlay(
                                Circle()
                                    .strokeBorder(isSelected ? Color.white : Color.white.opacity(0.25), lineWidth: isSelected ? 2.5 : 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            ColorPicker(
                "Custom…",
                selection: Binding(
                    get: { Color(nsColor: document.activeColor.nsColor) },
                    set: { newColor in
                        document.setColor(ColorRGBA(nsColor: NSColor(newColor)))
                    }
                ),
                supportsOpacity: false
            )
            .font(.system(size: 12, weight: .medium))
        }
        .padding(14)
        .frame(width: 196)
    }

    private var resizePopover: some View {
        let origW = max(1, document.baseImage.width)
        let origH = max(1, document.baseImage.height)
        let ratio = Double(origW) / Double(origH)

        return VStack(alignment: .leading, spacing: 10) {
            Text("Resize Image (px)")
                .font(.system(size: 12.5, weight: .semibold))

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Width").font(.caption).foregroundColor(.secondary)
                    TextField("Width", text: $resizeWidthText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 78)
                        .onChange(of: resizeWidthText) { _, newVal in
                            if lockAspectRatio, let w = Int(newVal), w > 0 {
                                let h = max(1, Int(round(Double(w) / ratio)))
                                if resizeHeightText != "\(h)" {
                                    resizeHeightText = "\(h)"
                                }
                            }
                        }
                }
                Text("×").padding(.top, 14).foregroundColor(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Height").font(.caption).foregroundColor(.secondary)
                    TextField("Height", text: $resizeHeightText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 78)
                        .onChange(of: resizeHeightText) { _, newVal in
                            if lockAspectRatio, let h = Int(newVal), h > 0 {
                                let w = max(1, Int(round(Double(h) * ratio)))
                                if resizeWidthText != "\(w)" {
                                    resizeWidthText = "\(w)"
                                }
                            }
                        }
                }
            }

            Toggle("Lock aspect ratio", isOn: $lockAspectRatio)
                .font(.system(size: 12))

            HStack(spacing: 6) {
                ForEach([50, 75, 100], id: \.self) { pct in
                    Button("\(pct)%") {
                        let nw = max(16, Int(round(Double(origW) * Double(pct) / 100.0)))
                        let nh = max(16, Int(round(Double(origH) * Double(pct) / 100.0)))
                        resizeWidthText = "\(nw)"
                        resizeHeightText = "\(nh)"
                    }
                    .controlSize(.small)
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { showResizePopover = false }
                    .controlSize(.small)
                Button("Apply") {
                    if let w = Int(resizeWidthText), let h = Int(resizeHeightText), w >= 16, h >= 16 {
                        document.applyResize(newPixelWidth: w, newPixelHeight: h)
                    }
                    showResizePopover = false
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 218)
    }
}

// MARK: - Native macOS Action Button (.buttonStyle(.glass) / .glassProminent on macOS 26+)

private struct NativeGlassActionButton: View {
    let title: String
    let systemImage: String
    let prominent: Bool
    let tooltip: String
    let action: () -> Void

    var body: some View {
        if #available(macOS 26.0, *), !UsnapRuntime.isSnapshotCapture {
            if prominent {
                Button(action: action) {
                    Label(title, systemImage: systemImage)
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .help(tooltip)
            } else {
                Button(action: action) {
                    Label(title, systemImage: systemImage)
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .help(tooltip)
            }
        } else {
            Button(action: action) {
                HStack(spacing: 5) {
                    Image(systemName: systemImage)
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 13)
                .frame(height: 34)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .modifier(LiquidGlassCapsule(tint: prominent ? Color.accentColor : nil, interactive: true))
            .help(tooltip)
        }
    }
}

// MARK: - Dead-Centered Native NSMenu Overflow Button (fixes SwiftUI Menu/NSPopUpButton left-shift)

private struct NativeOverflowMenuButton: NSViewRepresentable {
    let canClear: Bool
    let lastSavedURL: URL?
    let onSaveAs: () -> Void
    let onOpenFile: () -> Void
    let onZoomFit: () -> Void
    let onZoomActual: () -> Void
    let onClearAll: () -> Void
    let onOpenPreferences: () -> Void

    func makeNSView(context: Context) -> OverflowMenuNSButton {
        let btn = OverflowMenuNSButton()
        update(btn)
        return btn
    }

    func updateNSView(_ nsView: OverflowMenuNSButton, context: Context) {
        update(nsView)
    }

    private func update(_ btn: OverflowMenuNSButton) {
        btn.canClear = canClear
        btn.lastSavedURL = lastSavedURL
        btn.onSaveAs = onSaveAs
        btn.onOpenFile = onOpenFile
        btn.onZoomFit = onZoomFit
        btn.onZoomActual = onZoomActual
        btn.onClearAll = onClearAll
        btn.onOpenPreferences = onOpenPreferences
    }
}

private final class OverflowMenuNSButton: NSButton {
    var canClear = false
    var lastSavedURL: URL?
    var onSaveAs: (() -> Void)?
    var onOpenFile: (() -> Void)?
    var onZoomFit: (() -> Void)?
    var onZoomActual: (() -> Void)?
    var onClearAll: (() -> Void)?
    var onOpenPreferences: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        if let sym = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "More actions") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
                .applying(.init(paletteColors: [.white]))
            image = sym.withSymbolConfiguration(cfg) ?? sym
        }
        target = self
        action = #selector(openMenu)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func openMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let saveAs = NSMenuItem(title: "Save As…", action: #selector(handleSaveAs), keyEquivalent: "S")
        saveAs.keyEquivalentModifierMask = [.command, .shift]
        saveAs.target = self
        menu.addItem(saveAs)

        if lastSavedURL != nil {
            let reveal = NSMenuItem(title: "Reveal in Finder", action: #selector(handleReveal), keyEquivalent: "")
            reveal.target = self
            menu.addItem(reveal)
        }

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "Open Image…", action: #selector(handleOpenFile), keyEquivalent: "o")
        openItem.keyEquivalentModifierMask = [.command]
        openItem.target = self
        menu.addItem(openItem)

        let fitItem = NSMenuItem(title: "Zoom to Fit", action: #selector(handleZoomFit), keyEquivalent: "0")
        fitItem.keyEquivalentModifierMask = [.command]
        fitItem.target = self
        menu.addItem(fitItem)

        let actualItem = NSMenuItem(title: "Actual Size (100%)", action: #selector(handleZoomActual), keyEquivalent: "1")
        actualItem.keyEquivalentModifierMask = [.command]
        actualItem.target = self
        menu.addItem(actualItem)

        menu.addItem(.separator())

        let clearItem = NSMenuItem(title: "Clear All Markings", action: #selector(handleClearAll), keyEquivalent: "")
        clearItem.target = self
        clearItem.isEnabled = canClear
        menu.addItem(clearItem)

        menu.addItem(.separator())

        let prefsItem = NSMenuItem(title: "Settings…", action: #selector(handlePrefs), keyEquivalent: ",")
        prefsItem.keyEquivalentModifierMask = [.command]
        prefsItem.target = self
        menu.addItem(prefsItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 6), in: self)
    }

    @objc private func handleSaveAs() { onSaveAs?() }
    @objc private func handleReveal() {
        if let url = lastSavedURL {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
    @objc private func handleOpenFile() { onOpenFile?() }
    @objc private func handleZoomFit() { onZoomFit?() }
    @objc private func handleZoomActual() { onZoomActual?() }
    @objc private func handleClearAll() { onClearAll?() }
    @objc private func handlePrefs() { onOpenPreferences?() }
}

// MARK: - Native macOS Liquid Glass Helpers (macOS 26+ real GlassEffect + macOS 14-15 frosted fallback)

enum UsnapRuntime {
    static var isSnapshotCapture = false
}

private struct GlassGroupContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 26.0, *), !UsnapRuntime.isSnapshotCapture {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

private struct LiquidGlassCapsule: ViewModifier {
    let tint: Color?
    var interactive: Bool = false

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !UsnapRuntime.isSnapshotCapture {
            if let tint {
                if interactive {
                    content.glassEffect(.regular.tint(tint).interactive(), in: .capsule)
                } else {
                    content.glassEffect(.regular.tint(tint), in: .capsule)
                }
            } else {
                if interactive {
                    content.glassEffect(.regular.interactive(), in: .capsule)
                } else {
                    content.glassEffect(.regular, in: .capsule)
                }
            }
        } else {
            content
                .background(
                    ZStack {
                        Capsule().fill(.ultraThinMaterial)
                        if let tint {
                            Capsule().fill(
                                LinearGradient(
                                    colors: [tint.opacity(0.92), tint.opacity(0.76)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        } else {
                            Capsule().fill(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.14),
                                        Color(nsColor: NSColor(srgbRed: 0.11, green: 0.125, blue: 0.16, alpha: 0.68))
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        }
                    }
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.36), Color.white.opacity(0.08), Color.white.opacity(0.18)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.9
                        )
                )
                .shadow(color: .black.opacity(0.40), radius: 14, y: 6)
        }
    }
}

private struct LiquidGlassCircle: ViewModifier {
    let tint: Color?
    var interactive: Bool = false

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !UsnapRuntime.isSnapshotCapture {
            if let tint {
                if interactive {
                    content.glassEffect(.regular.tint(tint).interactive(), in: .circle)
                } else {
                    content.glassEffect(.regular.tint(tint), in: .circle)
                }
            } else {
                if interactive {
                    content.glassEffect(.regular.interactive(), in: .circle)
                } else {
                    content.glassEffect(.regular, in: .circle)
                }
            }
        } else {
            content
                .background(
                    ZStack {
                        Circle().fill(.ultraThinMaterial)
                        if let tint {
                            Circle().fill(
                                LinearGradient(
                                    colors: [tint.opacity(0.92), tint.opacity(0.76)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        } else {
                            Circle().fill(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.14),
                                        Color(nsColor: NSColor(srgbRed: 0.11, green: 0.125, blue: 0.16, alpha: 0.68))
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        }
                    }
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.38), Color.white.opacity(0.08), Color.white.opacity(0.18)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.9
                        )
                )
                .shadow(color: .black.opacity(0.40), radius: 14, y: 6)
        }
    }
}

// MARK: - Crisp Custom Vector Icons for Monosnap Arrow & Callout Tools

private struct TaperedArrowToolIcon: View {
    var body: some View {
        Canvas { ctx, size in
            let path = TaperedArrowGeometry.makePath(
                from: CGPoint(x: size.width * 0.20, y: size.height * 0.80),
                to: CGPoint(x: size.width * 0.82, y: size.height * 0.18),
                size: 1.5
            )
            ctx.fill(Path(path), with: .color(.white))
        }
        .frame(width: 22, height: 22)
    }
}

private struct CalloutToolIcon: View {
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Text("Aa")
                .font(.system(size: 12.5, weight: .bold))
                .foregroundColor(.white)
                .offset(x: -3, y: 2)
            Image(systemName: "arrow.up.right")
                .font(.system(size: 8.5, weight: .black))
                .foregroundColor(.white)
                .offset(x: 4, y: -4)
        }
        .frame(width: 26, height: 22)
    }
}

// MARK: - Bottom-Right Draggable Export Icon (Drag directly to Slack / T3 Code / Finder)

private struct DraggableExportIconView: NSViewRepresentable {
    let document: EditorDocument

    func makeNSView(context: Context) -> DragExportNSView {
        DragExportNSView(document: document)
    }

    func updateNSView(_ nsView: DragExportNSView, context: Context) {}
}

private final class DragExportNSView: NSView, NSDraggingSource {
    let document: EditorDocument

    init(document: EditorDocument) {
        self.document = document
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        if let sym = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Drag image") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
                .applying(.init(paletteColors: [.white]))
            let configured = sym.withSymbolConfiguration(cfg) ?? sym
            let sz = configured.size
            let drawRect = NSRect(
                x: (bounds.width - sz.width) * 0.5,
                y: (bounds.height - sz.height) * 0.5 + 1,
                width: sz.width,
                height: sz.height
            )
            configured.draw(in: drawRect)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let fileURL = document.writeTempFileForDrag() else { return }
        let draggingItem = NSDraggingItem(pasteboardWriter: fileURL as NSURL)

        let thumb = NSImage(systemSymbolName: "photo.fill", accessibilityDescription: nil)
            ?? NSImage(size: NSSize(width: 32, height: 32))
        draggingItem.setDraggingFrame(NSRect(x: 0, y: 0, width: 32, height: 32), contents: thumb)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return .copy
    }
}
