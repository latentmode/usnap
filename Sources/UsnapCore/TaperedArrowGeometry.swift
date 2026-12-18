import CoreGraphics
import Foundation

public struct TaperedArrowGeometry {
    public struct Metrics {
        public let tailHalfWidth: CGFloat
        public let neckHalfWidth: CGFloat
        public let headLength: CGFloat
        public let headHalfWidth: CGFloat
        public let neckDistance: CGFloat
        public let barbDistance: CGFloat
        public let cornerRadius: CGFloat
    }

    public static func metrics(length: CGFloat, size: CGFloat) -> Metrics {
        // Map slider size (1...10) to visually balanced Monosnap proportions
        let clampedSize = max(1.0, min(14.0, size))
        let baseScale = 0.55 + clampedSize * 0.22 // at size 4 => 1.43

        let idealHeadLength = 22.0 * baseScale
        let headLength = min(length * 0.68, max(12.0, idealHeadLength))
        let headScale = headLength / max(1.0, idealHeadLength)

        let headHalfWidth = headLength * 0.54
        let neckHalfWidth = min(headHalfWidth * 0.38, max(2.0, 3.8 * baseScale * headScale))
        let tailHalfWidth = min(neckHalfWidth * 0.20, max(0.55, 0.72 * baseScale * headScale))

        // Swept-back chevron notch: barbs sit slightly further back than the inner neck junction
        let barbDistance = max(0, length - headLength)
        let neckDistance = max(0, length - headLength * 0.68)
        let cornerRadius = min(2.0, max(0.7, headLength * 0.048))

        return Metrics(
            tailHalfWidth: tailHalfWidth,
            neckHalfWidth: neckHalfWidth,
            headLength: headLength,
            headHalfWidth: headHalfWidth,
            neckDistance: neckDistance,
            barbDistance: barbDistance,
            cornerRadius: cornerRadius
        )
    }

    /// Builds a closed Monosnap-style tapered arrow CGPath from `start` (tail) to `end` (tip).
    public static func makePath(from start: CGPoint, to end: CGPoint, size: CGFloat) -> CGPath {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 2.0 else {
            return CGPath(ellipseIn: CGRect(x: start.x - 2, y: start.y - 2, width: 4, height: 4), transform: nil)
        }

        let m = metrics(length: length, size: size)
        let ux = dx / length
        let uy = dy / length
        // Perpendicular unit vector
        let nx = -uy
        let ny = ux

        func pt(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
            CGPoint(
                x: start.x + ux * along + nx * across,
                y: start.y + uy * along + ny * across
            )
        }

        let tailLeft = pt(0, m.tailHalfWidth)
        let neckLeft = pt(m.neckDistance, m.neckHalfWidth)
        let barbLeft = pt(m.barbDistance, m.headHalfWidth)
        let tip = end
        let barbRight = pt(m.barbDistance, -m.headHalfWidth)
        let neckRight = pt(m.neckDistance, -m.neckHalfWidth)
        let tailRight = pt(0, -m.tailHalfWidth)

        let path = CGMutablePath()
        // Start cleanly at the midpoint of the tail edge
        let tailMid = CGPoint(x: (tailLeft.x + tailRight.x) * 0.5, y: (tailLeft.y + tailRight.y) * 0.5)
        path.move(to: tailMid)
        path.addArc(tangent1End: tailLeft, tangent2End: neckLeft, radius: m.tailHalfWidth)
        path.addArc(tangent1End: neckLeft, tangent2End: barbLeft, radius: m.cornerRadius * 0.7)
        path.addArc(tangent1End: barbLeft, tangent2End: tip, radius: m.cornerRadius)
        path.addArc(tangent1End: tip, tangent2End: barbRight, radius: m.cornerRadius * 0.85)
        path.addArc(tangent1End: barbRight, tangent2End: neckRight, radius: m.cornerRadius)
        path.addArc(tangent1End: neckRight, tangent2End: tailRight, radius: m.cornerRadius * 0.7)
        path.addArc(tangent1End: tailRight, tangent2End: tailMid, radius: m.tailHalfWidth)
        path.closeSubpath()
        return path
    }

    /// Computes a clean default label center/origin near the tail of a callout arrow.
    public static func defaultCalloutTextOrigin(
        start: CGPoint,
        end: CGPoint,
        fontSize: CGFloat
    ) -> CGPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = max(1.0, hypot(dx, dy))
        let ux = dx / length
        let uy = dy / length

        // Place text just behind the tail along -u, with a slight comfortable gap
        let gap = max(14.0, fontSize * 0.65)
        return CGPoint(
            x: start.x - ux * gap,
            y: start.y - uy * gap
        )
    }

    /// Distance from a point to a line segment.
    public static func distanceToSegment(point: CGPoint, a: CGPoint, b: CGPoint) -> CGFloat {
        let vx = b.x - a.x
        let vy = b.y - a.y
        let wx = point.x - a.x
        let wy = point.y - a.y
        let lenSq = vx * vx + vy * vy
        if lenSq < 0.0001 {
            return hypot(wx, wy)
        }
        let t = max(0, min(1, (wx * vx + wy * vy) / lenSq))
        let projX = a.x + t * vx
        let projY = a.y + t * vy
        return hypot(point.x - projX, point.y - projY)
    }
}
