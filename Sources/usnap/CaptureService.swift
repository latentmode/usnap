import AppKit
import Foundation
import UsnapCore

final class CaptureService {
    static let shared = CaptureService()
    private var isCapturing = false
    private var overlayController: ScreenSelectionOverlayController?

    private init() {}

    func captureArea(completion: @escaping (EditorDocument?) -> Void) {
        guard !isCapturing else { return }
        isCapturing = true

        // Remember active frontmost app name BEFORE overlay activates FastSnap
        let frontApp = NSWorkspace.shared.frontmostApplication
        let appName: String? = (frontApp?.bundleIdentifier == Bundle.main.bundleIdentifier)
            ? nil
            : frontApp?.localizedName

        let overlay = ScreenSelectionOverlayController()
        self.overlayController = overlay
        overlay.beginSelection { [weak self] cgRect in
            self?.overlayController = nil
            guard let cgRect else {
                self?.isCapturing = false
                completion(nil)
                return
            }
            self?.runScreenCapture(rect: cgRect, appName: appName, completion: completion)
        }
    }

    func captureFullscreen(completion: @escaping (EditorDocument?) -> Void) {
        guard !isCapturing else { return }
        isCapturing = true

        let frontApp = NSWorkspace.shared.frontmostApplication
        let appName: String? = (frontApp?.bundleIdentifier == Bundle.main.bundleIdentifier)
            ? nil
            : frontApp?.localizedName

        runScreenCapture(rect: nil, appName: appName, completion: completion)
    }

    private func runScreenCapture(rect: CGRect?, appName: String?, completion: @escaping (EditorDocument?) -> Void) {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("usnap-cap-\(UUID().uuidString).png")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")

        var args: [String] = []
        if let rect {
            let rx = Int(round(rect.origin.x))
            let ry = Int(round(rect.origin.y))
            let rw = max(1, Int(round(rect.size.width)))
            let rh = max(1, Int(round(rect.size.height)))
            args.append(contentsOf: ["-R", "\(rx),\(ry),\(rw),\(rh)"])
        }
        if !AppSettings.shared.playCaptureSound {
            args.append("-x") // silent
        }
        args.append(contentsOf: ["-t", "png", tempURL.path])
        process.arguments = args

        process.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                self?.isCapturing = false
                defer {
                    try? FileManager.default.removeItem(at: tempURL)
                }

                guard proc.terminationStatus == 0,
                      FileManager.default.fileExists(atPath: tempURL.path),
                      let doc = EditorDocument.fromImageURL(tempURL) else {
                    completion(nil)
                    return
                }
                // Guard against macOS returning a 100% transparent PNG when Screen Recording was denied
                if Self.isCompletelyTransparent(doc.baseImage) {
                    completion(nil)
                    return
                }
                doc.fileName = AppSettings.defaultFileName(appName: appName)
                completion(doc)
            }
        }

        do {
            try process.run()
        } catch {
            isCapturing = false
            completion(nil)
        }
    }

    func loadFromClipboard() -> EditorDocument? {
        let pb = NSPasteboard.general

        // 1. Direct PNG data (preserves Retina DPI cleanly when available)
        if let pngData = pb.data(forType: .png),
           let doc = documentFromImageData(pngData) {
            return doc
        }

        // 2. Direct TIFF data
        if let tiffData = pb.data(forType: .tiff),
           let doc = documentFromImageData(tiffData) {
            return doc
        }

        // 3. Copied image file URL (e.g. Cmd+C on a screenshot in Finder)
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for url in urls {
                if let doc = EditorDocument.fromImageURL(url) {
                    return doc
                }
            }
        }

        // 4. Fallback NSImage
        if let images = pb.readObjects(forClasses: [NSImage.self]) as? [NSImage],
           let img = images.first {
            return EditorDocument.fromNSImage(img, fileName: AppSettings.defaultFileName(appName: "Clipboard"))
        }

        return nil
    }

    private func documentFromImageData(_ data: Data) -> EditorDocument? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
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
            fileName: AppSettings.defaultFileName(appName: "Clipboard")
        )
    }

    /// Samples a tiny 8×8 downscale to detect 100% transparent captures caused by missing Screen Recording permission.
    private static func isCompletelyTransparent(_ cgImage: CGImage) -> Bool {
        let alphaInfo = cgImage.alphaInfo
        guard alphaInfo != .none && alphaInfo != .noneSkipFirst && alphaInfo != .noneSkipLast else {
            return false
        }
        let sampleSize = 8
        var pixels = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return false
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))
        for i in stride(from: 3, to: pixels.count, by: 4) {
            if pixels[i] > 0 { return false }
        }
        return true
    }
}
