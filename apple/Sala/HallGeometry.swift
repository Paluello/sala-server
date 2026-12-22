import simd

/// Points of the 3D hall, in metres. The screen stands at z = 0 and faces the audience, towards positive z.
struct HallMesh {
    var values: [Float] = []
    var count: Int { values.count / 8 }

    mutating func add(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ u: Float = 0, _ v: Float = 0) {
        values += [p.x, p.y, p.z, n.x, n.y, n.z, u, v]
    }

    /// A rectangle given its centre and half sides; `uv` runs from the top left corner.
    mutating func quad(center c: SIMD3<Float>, right r: SIMD3<Float>, up u: SIMD3<Float>, normal n: SIMD3<Float>, uScale: Float = 1) {
        let a = c - r + u, b = c + r + u, d = c - r - u, e = c + r - u
        add(a, n, 0, 0); add(d, n, 0, 1); add(b, n, uScale, 0)
        add(b, n, uScale, 0); add(d, n, 0, 1); add(e, n, uScale, 1)
    }

    /// Five faces: the one at the back is never seen.
    mutating func box(center c: SIMD3<Float>, right r: SIMD3<Float>, up u: SIMD3<Float>, out o: SIMD3<Float>) {
        quad(center: c + o, right: r, up: u, normal: normalize(o))
        quad(center: c + r, right: -o, up: u, normal: normalize(r))
        quad(center: c - r, right: o, up: u, normal: normalize(-r))
        quad(center: c + u, right: r, up: -o, normal: normalize(u))
        quad(center: c - u, right: r, up: o, normal: normalize(-u))
    }
}

enum HallPlan {
    static let screenWidth: Float = 12, screenHeight: Float = 6.75, screenY: Float = 4.6
    static let fieldOfView: Float = 50 * .pi / 180
    static let tangent: Float = 0.46630766

    // The side walls open like a fan, so the posters can already be read from the seat.
    private static let wallStart = SIMD3<Float>(8, 0, -0.2)
    private static let along = normalize(SIMD3<Float>(6.2, 0, 17))
    private static let wallNormal = SIMD3<Float>(-along.z, 0, along.x)

    /// A point `s` metres along a wall and `out` metres away from it. `side` is -1 for left, 1 for right.
    static func onWall(_ s: Float, side: Float, out: Float = 0, y: Float) -> SIMD3<Float> {
        var q = wallStart + along * s + wallNormal * out
        q.x *= side
        q.y = y
        return q
    }

    static func normal(side: Float) -> SIMD3<Float> { SIMD3(side * wallNormal.x, 0, wallNormal.z) }
    /// The direction that is "right" for someone looking at the wall.
    static func right(side: Float) -> SIMD3<Float> {
        let n = normal(side: side)
        return SIMD3(n.z, 0, -n.x)
    }

    static func wall(side: Float) -> HallMesh {
        var m = HallMesh()
        m.quad(center: onWall(13, side: side, y: 5.1), right: right(side: side) * 13, up: SIMD3(0, 5.2, 0), normal: normal(side: side), uScale: 26)
        return m
    }

    static var floor: HallMesh {
        var m = HallMesh()
        m.quad(center: SIMD3(0, 0, 18), right: SIMD3(20, 0, 0), up: SIMD3(0, 0, -20), normal: SIMD3(0, 1, 0))
        return m
    }

    static var ceiling: HallMesh {
        var m = HallMesh()
        m.quad(center: SIMD3(0, 10, 14), right: SIMD3(20, 0, 0), up: SIMD3(0, -0.75, 15), normal: SIMD3(0, -1, 0))
        return m
    }

    static var front: HallMesh {
        var m = HallMesh()
        m.quad(center: SIMD3(0, 5, -0.12), right: SIMD3(15, 0, 0), up: SIMD3(0, 7, 0), normal: SIMD3(0, 0, 1))
        m.box(center: SIMD3(0, 0.42, 0.4), right: SIMD3(8.5, 0, 0), up: SIMD3(0, 0.425, 0), out: SIMD3(0, 0, 0.75))
        return m
    }

    static var masking: HallMesh {
        var m = HallMesh()
        m.quad(center: SIMD3(0, screenY, -0.03), right: SIMD3(screenWidth / 2 + 0.25, 0, 0), up: SIMD3(0, screenHeight / 2 + 0.25, 0), normal: SIMD3(0, 0, 1))
        return m
    }

    static var screen: HallMesh {
        var m = HallMesh()
        m.quad(center: SIMD3(0, screenY, 0), right: SIMD3(screenWidth / 2, 0, 0), up: SIMD3(0, screenHeight / 2, 0), normal: SIMD3(0, 0, 1))
        return m
    }

    /// A strip whose folds are made by the shader while the curtain opens.
    static var curtain: HallMesh {
        var m = HallMesh()
        let steps = 260, n = SIMD3<Float>(0, 0, 1)
        for i in 0..<steps {
            let a = Float(i) / Float(steps), b = Float(i + 1) / Float(steps)
            let low: Float = 0.7, high: Float = 9.3
            m.add(SIMD3(a, high, 0), n, a, 0); m.add(SIMD3(a, low, 0), n, a, 1); m.add(SIMD3(b, high, 0), n, b, 0)
            m.add(SIMD3(b, high, 0), n, b, 0); m.add(SIMD3(a, low, 0), n, a, 1); m.add(SIMD3(b, low, 0), n, b, 1)
        }
        return m
    }

    static var bulbs: HallMesh {
        var m = HallMesh()
        for i in 0..<40 {
            let z = 2.5 + Float(i / 5) * 2.38, x = Float(i % 5 - 2) * (3.1 + z * 0.06)
            let c = SIMD3<Float>(x, 10 - 0.05 * (z - 14) - 0.04, z), down = SIMD3<Float>(0, -1, 0)
            for k in 0..<10 {
                let a = Float(k) / 10 * 2 * .pi, b = Float(k + 1) / 10 * 2 * .pi
                m.add(c, down)
                m.add(c + SIMD3(cos(a), 0, sin(a)) * 0.09, down)
                m.add(c + SIMD3(cos(b), 0, sin(b)) * 0.09, down)
            }
        }
        return m
    }

    // MARK: - Seats

    /// The back of a seat: a rounded outline with soft edges, seen from the rows behind.
    static var seatBack: HallMesh {
        let w: Float = 0.33
        var outline: [SIMD2<Float>] = [SIMD2(-w, 0), SIMD2(-w, 0.3), SIMD2(-w, 0.62)]
        func curve(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ d: SIMD2<Float>) {
            for i in 1...8 {
                let t = Float(i) / 8, s = 1 - t
                let p1 = a * (s * s * s) + b * (3 * s * s * t)
                let p2 = c * (3 * s * t * t) + d * (t * t * t)
                outline.append(p1 + p2)
            }
        }
        curve(SIMD2(-w, 0.62), SIMD2(-w, 0.98), SIMD2(-w * 0.72, 1.02), SIMD2(0, 1.02))
        curve(SIMD2(0, 1.02), SIMD2(w * 0.72, 1.02), SIMD2(w, 0.98), SIMD2(w, 0.62))
        outline += [SIMD2(w, 0.3), SIMD2(w, 0)]
        let n = outline.count
        // Clockwise outline: the outside is on the left of each step.
        let outward: [SIMD2<Float>] = (0..<n).map { i in
            let d = outline[min(n - 1, i + 1)] - outline[max(0, i - 1)]
            return normalize(SIMD2(-d.y, d.x))
        }
        // Rings from the front of the backrest to the rear, with a rounded edge on both sides.
        var rings: [(offset: Float, z: Float, side: Float, depth: Float)] = []
        for k in 0...3 { let a = Float(k) / 3 * .pi / 2; rings.append((0.035 * sin(a), -0.05 * cos(a), sin(a), -cos(a))) }
        for k in 0...3 { let a = Float(k) / 3 * .pi / 2; rings.append((0.035 * cos(a), 0.1 + 0.05 * sin(a), cos(a), sin(a))) }
        func point(_ r: Int, _ i: Int) -> (SIMD3<Float>, SIMD3<Float>) {
            let ring = rings[r], p = outline[i] + outward[i] * ring.offset
            return (SIMD3(p.x, p.y, ring.z), normalize(SIMD3(outward[i].x * ring.side, outward[i].y * ring.side, ring.depth)))
        }
        var m = HallMesh()
        for r in 0..<(rings.count - 1) {
            for i in 0..<(n - 1) {
                let a = point(r, i), b = point(r, i + 1), c = point(r + 1, i), d = point(r + 1, i + 1)
                m.add(a.0, a.1); m.add(b.0, b.1); m.add(c.0, c.1)
                m.add(c.0, c.1); m.add(b.0, b.1); m.add(d.0, d.1)
            }
        }
        for (r, nz) in [(0, Float(-1)), (rings.count - 1, Float(1))] {
            let center = SIMD3<Float>(0, 0, rings[r].z)   // on the bottom edge, or the fan leaves a hole there
            let normal = SIMD3<Float>(0, 0, nz)
            for i in 0..<(n - 1) { m.add(center, normal); m.add(point(r, i).0, normal); m.add(point(r, i + 1).0, normal) }
        }
        return m
    }

    static var armrest: HallMesh {
        var m = HallMesh()
        m.box(center: .zero, right: SIMD3(0.045, 0, 0), up: SIMD3(0, 0.035, 0), out: SIMD3(0, 0, 0.17))
        return m
    }

    /// x, y, z and rotation of every seat: curved rows, rising towards the back, with two aisles.
    static var seats: [SIMD4<Float>] {
        var all: [SIMD4<Float>] = []
        for row in 0..<17 {
            let z = 5.4 + Float(row) * 1.16, half = 4.6 + z * 0.36, step: Float = 0.84
            var x = -half
            while x <= half {
                if abs(abs(x) - (2.9 + z * 0.05)) >= 0.5 {
                    let shift: Float = row % 2 == 1 ? step / 2 : 0
                    all.append(SIMD4(x + shift, 0.1 + Float(row) * 0.125, z - x * x * 0.013, x * 0.012))
                }
                x += step
            }
        }
        return all
    }
}
