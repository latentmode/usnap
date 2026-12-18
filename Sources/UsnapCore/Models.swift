import AppKit
import CoreGraphics
import Foundation

public enum ToolType: String, CaseIterable, Identifiable, Codable, Sendable {
    case select
    case arrow
    case rectangle
    case line
    case ellipse
    case freehand
    case text
    case callout
    case blur
    case crop

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .select: return "Select"
        case .arrow: return "Arrow"
        case .rectangle: return "Rectangle"
        case .line: return "Line"
        case .ellipse: return "Ellipse"
        case .freehand: return "Freehand"
        case .text: return "Text"
        case .callout: return "Text & Arrow"
        case .blur: return "Blur / Pixelate"
        case .crop: return "Crop"
        }
    }

    public var shortcutHint: String {
        switch self {
        case .select: return "V"
        case .arrow: return "A"
        case .rectangle: return "R"
        case .line: return "L"
        case .ellipse: return "O"
        case .freehand: return "P"
        case .text: return "T"
        case .callout: return "C"
        case .blur: return "B"
        case .crop: return "K"
        }
    }
}

public enum ExportFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case png = "png"
    case jpg = "jpg"

    public var id: String { rawValue }
    public var fileExtension: String { rawValue }
    public var label: String { ".\(rawValue)" }
}

public enum BlurStyle: String, CaseIterable, Codable, Sendable {
    case pixelate
    case gaussian
}

public struct ColorRGBA: Equatable, Hashable, Codable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public init(nsColor: NSColor) {
        let rgb = nsColor.usingColorSpace(.sRGB) ?? nsColor
        self.r = Double(rgb.redComponent)
        self.g = Double(rgb.greenComponent)
        self.b = Double(rgb.blueComponent)
        self.a = Double(rgb.alphaComponent)
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
    }

    public var luminance: Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    public func adjustedBrightness(_ factor: Double) -> ColorRGBA {
        ColorRGBA(
            r: min(1.0, max(0.0, r * factor + (factor > 1 ? (factor - 1) * 0.25 : 0))),
            g: min(1.0, max(0.0, g * factor + (factor > 1 ? (factor - 1) * 0.25 : 0))),
            b: min(1.0, max(0.0, b * factor + (factor > 1 ? (factor - 1) * 0.25 : 0))),
            a: a
        )
    }

    // Curated vibrant Monosnap-style palette
    public static let monosnapRed = ColorRGBA(r: 0.96, g: 0.06, b: 0.06)
    public static let monosnapBlue = ColorRGBA(r: 0.03, g: 0.42, b: 0.88)
    public static let brightGreen = ColorRGBA(r: 0.06, g: 0.74, b: 0.32)
    public static let vibrantOrange = ColorRGBA(r: 1.0, g: 0.45, b: 0.0)
    public static let goldenYellow = ColorRGBA(r: 1.0, g: 0.80, b: 0.0)
    public static let vividPurple = ColorRGBA(r: 0.56, g: 0.20, b: 0.92)
    public static let hotPink = ColorRGBA(r: 0.95, g: 0.16, b: 0.56)
    public static let cyanTeal = ColorRGBA(r: 0.0, g: 0.72, b: 0.84)
    public static let pureWhite = ColorRGBA(r: 1.0, g: 1.0, b: 1.0)
    public static let richBlack = ColorRGBA(r: 0.10, g: 0.10, b: 0.12)

    public static let presets: [ColorRGBA] = [
        .monosnapRed,
        .monosnapBlue,
        .brightGreen,
        .vibrantOrange,
        .goldenYellow,
        .vividPurple,
        .hotPink,
        .cyanTeal,
        .pureWhite,
        .richBlack
    ]
}

public struct Point2D: Equatable, Hashable, Codable, Sendable {
    public var x: CGFloat
    public var y: CGFloat

    public init(_ x: CGFloat, _ y: CGFloat) {
        self.x = x
        self.y = y
    }

    public init(_ point: CGPoint) {
        self.x = point.x
        self.y = point.y
    }

    public var cgPoint: CGPoint {
        CGPoint(x: x, y: y)
    }

    public func offset(dx: CGFloat, dy: CGFloat) -> Point2D {
        Point2D(x + dx, y + dy)
    }

    public func distance(to other: Point2D) -> CGFloat {
        hypot(other.x - x, other.y - y)
    }
}

public struct Rect2D: Equatable, Hashable, Codable, Sendable {
    public var x: CGFloat
    public var y: CGFloat
    public var width: CGFloat
    public var height: CGFloat

    public init(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(_ rect: CGRect) {
        let std = rect.standardized
        self.x = std.origin.x
        self.y = std.origin.y
        self.width = std.size.width
        self.height = std.size.height
    }

    public init(from a: Point2D, to b: Point2D) {
        self.x = min(a.x, b.x)
        self.y = min(a.y, b.y)
        self.width = abs(b.x - a.x)
        self.height = abs(b.y - a.y)
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    public func offset(dx: CGFloat, dy: CGFloat) -> Rect2D {
        Rect2D(x: x + dx, y: y + dy, width: width, height: height)
    }
}

public enum AnnotationKind: Equatable, Codable, Sendable {
    case arrow(start: Point2D, end: Point2D)
    case rectangle(rect: Rect2D)
    case line(start: Point2D, end: Point2D)
    case ellipse(rect: Rect2D)
    case freehand(points: [Point2D])
    case text(origin: Point2D, text: String)
    case callout(start: Point2D, end: Point2D, text: String, textOrigin: Point2D)
    case blur(rect: Rect2D, style: BlurStyle)
}

public struct Annotation: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var kind: AnnotationKind
    public var color: ColorRGBA
    /// Normalized size value from 1.0 (thin/small) to 10.0 (thick/large). Default 4.0.
    public var size: CGFloat

    public init(
        id: UUID = UUID(),
        kind: AnnotationKind,
        color: ColorRGBA,
        size: CGFloat
    ) {
        self.id = id
        self.kind = kind
        self.color = color
        self.size = size
    }

    /// Stroke thickness in logical points for shapes/lines/freehand
    public var strokeWidth: CGFloat {
        1.5 + size * 1.15
    }

    /// Font size in logical points for Text and Callout
    public var fontSize: CGFloat {
        13.0 + size * 3.8
    }

    /// Pixelation block size in logical points for Blur
    public var pixelateScale: CGFloat {
        3.5 + size * 1.35
    }

    public var isTextual: Bool {
        switch kind {
        case .text, .callout:
            return true
        default:
            return false
        }
    }

    public func translated(dx: CGFloat, dy: CGFloat) -> Annotation {
        var copy = self
        switch copy.kind {
        case .arrow(let s, let e):
            copy.kind = .arrow(start: s.offset(dx: dx, dy: dy), end: e.offset(dx: dx, dy: dy))
        case .line(let s, let e):
            copy.kind = .line(start: s.offset(dx: dx, dy: dy), end: e.offset(dx: dx, dy: dy))
        case .rectangle(let r):
            copy.kind = .rectangle(rect: r.offset(dx: dx, dy: dy))
        case .ellipse(let r):
            copy.kind = .ellipse(rect: r.offset(dx: dx, dy: dy))
        case .freehand(let pts):
            copy.kind = .freehand(points: pts.map { $0.offset(dx: dx, dy: dy) })
        case .text(let origin, let text):
            copy.kind = .text(origin: origin.offset(dx: dx, dy: dy), text: text)
        case .callout(let s, let e, let text, let textOrigin):
            copy.kind = .callout(
                start: s.offset(dx: dx, dy: dy),
                end: e.offset(dx: dx, dy: dy),
                text: text,
                textOrigin: textOrigin.offset(dx: dx, dy: dy)
            )
        case .blur(let r, let style):
            copy.kind = .blur(rect: r.offset(dx: dx, dy: dy), style: style)
        }
        return copy
    }

    public func scaled(sx: CGFloat, sy: CGFloat) -> Annotation {
        var copy = self
        let uniform = (sx + sy) * 0.5
        copy.size = max(1.0, min(14.0, copy.size * uniform))
        switch copy.kind {
        case .arrow(let s, let e):
            copy.kind = .arrow(start: Point2D(s.x * sx, s.y * sy), end: Point2D(e.x * sx, e.y * sy))
        case .line(let s, let e):
            copy.kind = .line(start: Point2D(s.x * sx, s.y * sy), end: Point2D(e.x * sx, e.y * sy))
        case .rectangle(let r):
            copy.kind = .rectangle(rect: Rect2D(x: r.x * sx, y: r.y * sy, width: r.width * sx, height: r.height * sy))
        case .ellipse(let r):
            copy.kind = .ellipse(rect: Rect2D(x: r.x * sx, y: r.y * sy, width: r.width * sx, height: r.height * sy))
        case .freehand(let pts):
            copy.kind = .freehand(points: pts.map { Point2D($0.x * sx, $0.y * sy) })
        case .text(let o, let text):
            copy.kind = .text(origin: Point2D(o.x * sx, o.y * sy), text: text)
        case .callout(let s, let e, let text, let to):
            copy.kind = .callout(
                start: Point2D(s.x * sx, s.y * sy),
                end: Point2D(e.x * sx, e.y * sy),
                text: text,
                textOrigin: Point2D(to.x * sx, to.y * sy)
            )
        case .blur(let r, let style):
            copy.kind = .blur(rect: Rect2D(x: r.x * sx, y: r.y * sy, width: r.width * sx, height: r.height * sy), style: style)
        }
        return copy
    }
}

public enum ControlHandle: Equatable, Hashable, Sendable {
    case startPoint
    case endPoint
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case textPosition
}

public struct EditorSnapshot: Sendable {
    public let baseImage: CGImage
    public let logicalSize: CGSize
    public let pixelScale: CGFloat
    public let annotations: [Annotation]

    public init(baseImage: CGImage, logicalSize: CGSize, pixelScale: CGFloat, annotations: [Annotation]) {
        self.baseImage = baseImage
        self.logicalSize = logicalSize
        self.pixelScale = pixelScale
        self.annotations = annotations
    }
}
