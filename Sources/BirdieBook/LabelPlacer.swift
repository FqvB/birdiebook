import CoreGraphics

/// Finds a place for each label of a drawing: as close as possible to what it names, but never on top of ground that
/// has to stay visible, or of another label.
struct LabelPlacer {
    /// A spot the label may belong to, with how much worse it is than the others, in points of distance.
    typealias Anchor = (position: CGPoint, cost: CGFloat)

    private let area: CGRect
    private let keptClear: Coverage
    private let preferablyClear: Coverage
    private var taken: [CGRect] = []

    /// `lines` are only covered when there is no better place close by.
    init(area: CGRect, keepingClear shapes: [CGPath], lines: [CGPath]) {
        self.area = area
        keptClear = Coverage(of: shapes, isFilled: true, in: area)
        preferablyClear = Coverage(of: lines, isFilled: false, in: area)
    }

    /// How much of a rectangle lies on ground that has to stay visible, from 0 to 1.
    func coveredPart(of rectangle: CGRect) -> CGFloat { keptClear.part(of: rectangle) }

    mutating func reserve(_ rectangle: CGRect) { taken.append(rectangle) }

    /// Returns where the label goes, and the anchor it is closest to.
    mutating func place(size: CGSize, near anchors: [Anchor]) -> (frame: CGRect, anchor: CGPoint) {
        let room = area.insetBy(dx: 1, dy: 1)
        var best = (cost: CGFloat.infinity, frame: CGRect(origin: room.origin, size: size))
        for x in stride(from: room.minX, through: room.maxX - size.width, by: 1.5) {
            for y in stride(from: room.minY, through: room.maxY - size.height, by: 1.5) {
                let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
                // On a crowded page some place still has to win, so nothing is forbidden outright, only very costly.
                var cost = CGFloat.infinity
                for anchor in anchors { cost = min(cost, reach(from: anchor, to: frame)) }
                guard cost < best.cost else { continue }
                let hidden = keptClear.part(of: frame)
                if hidden > 0 { cost += 1000 + 3000 * hidden }
                if taken.contains(where: { $0.intersects(frame) }) { cost += 5000 }
                let hiddenLines = preferablyClear.part(of: frame)
                if hiddenLines > 0 { cost += 6 + 20 * hiddenLines }
                if cost < best.cost { best = (cost, frame) }
            }
        }
        taken.append(best.frame.insetBy(dx: -1, dy: -1))
        let nearest = anchors.min { reach(from: $0, to: best.frame) < reach(from: $1, to: best.frame) }
        return (best.frame, nearest?.position ?? best.frame.origin)
    }

    private func reach(from anchor: Anchor, to frame: CGRect) -> CGFloat {
        distanceBetween(anchor.position, frame.closestPoint(to: anchor.position)) + anchor.cost
    }
}

/// Which parts of an area are covered by shapes, prepared so that any rectangle can be checked at once.
private struct Coverage {
    private static let pixelsPerPoint: CGFloat = 2

    private let area: CGRect
    private let width: Int
    private let height: Int
    /// The number of covered pixels to the left of and below each pixel.
    private var sums: [Int32]

    init(of shapes: [CGPath], isFilled: Bool, in area: CGRect) {
        self.area = area
        width = Int((area.width * Self.pixelsPerPoint).rounded(.up))
        height = Int((area.height * Self.pixelsPerPoint).rounded(.up))
        sums = [Int32](repeating: 0, count: (width + 1) * (height + 1))
        guard !shapes.isEmpty, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return }
        context.scaleBy(x: Self.pixelsPerPoint, y: Self.pixelsPerPoint)
        context.translateBy(x: -area.minX, y: -area.minY)
        context.setFillColor(gray: 1, alpha: 1)
        context.setStrokeColor(gray: 1, alpha: 1)
        context.setLineWidth(1.5) // The outline too, with a little space around it.
        for shape in shapes {
            context.addPath(shape)
            context.drawPath(using: isFilled ? .fillStroke : .stroke)
        }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        for row in 0..<height {
            var rowSum: Int32 = 0
            for column in 0..<width {
                // The first row of a bitmap is its top one.
                if pixels[(height - 1 - row) * width + column] > 0 { rowSum += 1 }
                sums[(row + 1) * (width + 1) + column + 1] = sums[row * (width + 1) + column + 1] + rowSum
            }
        }
    }

    func part(of rectangle: CGRect) -> CGFloat {
        func pixel(_ distance: CGFloat, _ limit: Int, _ rule: FloatingPointRoundingRule) -> Int {
            min(max(Int((distance * Self.pixelsPerPoint).rounded(rule)), 0), limit)
        }
        let left = pixel(rectangle.minX - area.minX, width, .down), right = pixel(rectangle.maxX - area.minX, width, .up)
        let bottom = pixel(rectangle.minY - area.minY, height, .down), top = pixel(rectangle.maxY - area.minY, height, .up)
        guard right > left, top > bottom else { return 0 }
        func sum(_ column: Int, _ row: Int) -> Int32 { sums[row * (width + 1) + column] }
        let covered = sum(right, top) - sum(left, top) - sum(right, bottom) + sum(left, bottom)
        return CGFloat(covered) / CGFloat((right - left) * (top - bottom))
    }
}

extension CGRect {
    func closestPoint(to point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, minX), maxX), y: min(max(point.y, minY), maxY))
    }
}
