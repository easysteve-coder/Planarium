import Foundation

/// Neutral plane geometry of one simple polygon (no holes, no second contour),
/// shared by any source that needs a drawn area; it knows no device, grid or
/// unit. Points are (x, y) in any consistent unit; both windings are allowed.
public enum PlanarPolygon {
    public typealias Point = SIMD2<Double>

    /// Twice the signed area (positive counter-clockwise).
    public static func doubledSignedArea(_ points: [Point]) -> Double {
        guard points.count >= 3 else { return 0 }
        var sum = 0.0
        for i in points.indices {
            let a = points[i], b = points[(i + 1) % points.count]
            sum += a.x * b.y - b.x * a.y
        }
        return sum
    }

    public static func area(_ points: [Point]) -> Double { abs(doubledSignedArea(points)) / 2 }

    /// A simple contour: at least three finite points, no two closer than
    /// `minimumSpacing`, no edge crossing or touching a non-adjacent edge, no
    /// fold back along an adjacent edge, and at least `minimumArea`.
    public static func isSimple(_ points: [Point], minimumSpacing: Double, minimumArea: Double) -> Bool {
        let n = points.count
        guard n >= 3, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return false }
        for i in 0..<n {
            for j in (i + 1)..<n where distance(points[i], points[j]) < minimumSpacing { return false }
        }
        for i in 0..<n {
            let a = points[i], b = points[(i + 1) % n], c = points[(i + 2) % n]
            // Fold: the next edge runs back along this one.
            let u = b - a, v = c - b
            if abs(cross(u, v)) <= 1e-12 * max(1, length(u) * length(v)), dot(u, v) < 0 { return false }
            // Every edge that shares no corner with this one.
            for j in 0..<n where j != i && j != (i + 1) % n && (j + 1) % n != i {
                if segmentsTouch(a, b, points[j], points[(j + 1) % n]) { return false }
            }
        }
        return area(points) >= minimumArea
    }

    /// Inside or on the boundary (within `onEdge`).
    public static func contains(_ q: Point, _ points: [Point], onEdge: Double = 1e-9) -> Bool {
        guard points.count >= 3 else { return false }
        if boundaryDistance(q, points) <= onEdge { return true }
        var inside = false
        var j = points.count - 1
        for i in points.indices {
            let a = points[i], b = points[j]
            if (a.y > q.y) != (b.y > q.y), q.x < (b.x - a.x) * (q.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    /// The distance to the nearest point of the boundary (a real edge, never a
    /// bounding box or the centre).
    public static func boundaryDistance(_ q: Point, _ points: [Point]) -> Double {
        var best = Double.infinity
        for i in points.indices {
            best = min(best, segmentDistance(q, points[i], points[(i + 1) % points.count]))
        }
        return best
    }

    static func segmentDistance(_ q: Point, _ a: Point, _ b: Point) -> Double {
        let ab = b - a, l = dot(ab, ab)
        guard l > 0 else { return distance(q, a) }
        let t = min(max(dot(q - a, ab) / l, 0), 1)
        return distance(q, a + ab * t)
    }

    /// Crossing or touching (collinear overlap and an end on the other segment count).
    static func segmentsTouch(_ a: Point, _ b: Point, _ c: Point, _ d: Point) -> Bool {
        let eps = 1e-12
        func orient(_ p: Point, _ q: Point, _ r: Point) -> Int {
            let v = cross(q - p, r - p)
            return v > eps ? 1 : v < -eps ? -1 : 0
        }
        func onSegment(_ p: Point, _ q: Point, _ r: Point) -> Bool {
            min(p.x, r.x) - eps <= q.x && q.x <= max(p.x, r.x) + eps && min(p.y, r.y) - eps <= q.y && q.y <= max(p.y, r.y) + eps
        }
        let o1 = orient(a, b, c), o2 = orient(a, b, d), o3 = orient(c, d, a), o4 = orient(c, d, b)
        if o1 != o2 && o3 != o4 && o1 != 0 && o2 != 0 && o3 != 0 && o4 != 0 { return true }
        if o1 == 0 && onSegment(a, c, b) { return true }
        if o2 == 0 && onSegment(a, d, b) { return true }
        if o3 == 0 && onSegment(c, a, d) { return true }
        if o4 == 0 && onSegment(c, b, d) { return true }
        return false
    }

    static func cross(_ u: Point, _ v: Point) -> Double { u.x * v.y - u.y * v.x }
    static func dot(_ u: Point, _ v: Point) -> Double { u.x * v.x + u.y * v.y }
    static func length(_ u: Point) -> Double { dot(u, u).squareRoot() }
    static func distance(_ p: Point, _ q: Point) -> Double { length(p - q) }
}
