#if os(iOS)
import CoreMotion
#endif
import MetalKit
import simd
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// What every 3D hall shares: the device, the compiled shaders and the shapes of the room.
@MainActor
final class HallEngine {
    static let shared: HallEngine? = HallEngine()

    enum Kind: CaseIterable { case wall, floor, seat, curtain, ceiling, front, solid, screen, card, sign, halo }

    let device: MTLDevice
    let queue: MTLCommandQueue
    let depth: MTLDepthStencilState
    let depthReadOnly: MTLDepthStencilState
    private(set) var pipelines: [Kind: MTLRenderPipelineState] = [:]

    struct Shape { let buffer: MTLBuffer; let count: Int }
    let walls: [Shape], floor: Shape, ceiling: Shape, front: Shape, masking: Shape, screen: Shape, curtain: Shape, bulbs: Shape
    let seatBack: Shape, armrest: Shape
    let seats: MTLBuffer, arms: MTLBuffer, seatCount: Int

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue

        let writing = MTLDepthStencilDescriptor()
        writing.depthCompareFunction = .lessEqual
        writing.isDepthWriteEnabled = true
        let reading = MTLDepthStencilDescriptor()
        reading.depthCompareFunction = .lessEqual
        reading.isDepthWriteEnabled = false
        guard let depth = device.makeDepthStencilState(descriptor: writing),
              let depthReadOnly = device.makeDepthStencilState(descriptor: reading) else { return nil }
        self.depth = depth
        self.depthReadOnly = depthReadOnly

        func shape(_ mesh: HallMesh) -> Shape? {
            device.makeBuffer(bytes: mesh.values, length: mesh.values.count * 4).map { Shape(buffer: $0, count: mesh.count) }
        }
        let places = HallPlan.seats
        let rests = places.map { SIMD4<Float>($0.x + 0.42, $0.y + 0.5, $0.z - 0.14, $0.w) }
        guard let left = shape(HallPlan.wall(side: -1)), let right = shape(HallPlan.wall(side: 1)),
              let floor = shape(HallPlan.floor), let ceiling = shape(HallPlan.ceiling), let front = shape(HallPlan.front),
              let masking = shape(HallPlan.masking), let screen = shape(HallPlan.screen), let curtain = shape(HallPlan.curtain),
              let bulbs = shape(HallPlan.bulbs), let seatBack = shape(HallPlan.seatBack), let armrest = shape(HallPlan.armrest),
              let seats = device.makeBuffer(bytes: places, length: places.count * 16),
              let arms = device.makeBuffer(bytes: rests, length: rests.count * 16) else { return nil }
        self.walls = [left, right]
        self.floor = floor; self.ceiling = ceiling; self.front = front; self.masking = masking; self.screen = screen
        self.curtain = curtain; self.bulbs = bulbs; self.seatBack = seatBack; self.armrest = armrest
        self.seats = seats; self.arms = arms; self.seatCount = places.count

        do {
            let library = try device.makeLibrary(source: HallShaders.source, options: nil)
            for kind in Kind.allCases {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: kind == .seat ? "seatVertex" : kind == .curtain ? "curtainVertex" : "plainVertex")
                d.fragmentFunction = library.makeFunction(name: "\(kind)Fragment")
                d.colorAttachments[0].pixelFormat = .bgra8Unorm
                d.depthAttachmentPixelFormat = .depth32Float
                d.rasterSampleCount = 4
                if kind == .sign || kind == .halo {
                    let c = d.colorAttachments[0]!
                    c.isBlendingEnabled = true
                    c.sourceRGBBlendFactor = .one
                    c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    c.sourceAlphaBlendFactor = .one
                    c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                pipelines[kind] = try device.makeRenderPipelineState(descriptor: d)
            }
        } catch {
            NSLog("Sala: la sala 3D non si apre: \(error)")
            return nil
        }
    }

    func texture(_ image: UIImage, width: Int, height: Int) -> MTLTexture? {
        texture(PictureBitmap.rgba(image, width: width, height: height), width: width, height: height, mipmapped: true)
    }

    func texture(_ pixels: [UInt8], width: Int, height: Int, mipmapped: Bool) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: mipmapped)
        d.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: d) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)
        if mipmapped, let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            commands.commit()
        }
        return texture
    }
}

/// One 3D cinema: what is on its screen, which posters hang on the walls, and where the viewer is looking.
@MainActor
final class Hall: NSObject, MTKViewDelegate {
    enum Place { case home, left, right, film, theatre, full }

    struct Poster: Equatable {
        let id: String
        let progress: Double
    }

    /// Called with the id of the poster touched.
    var onPoster: (String) -> Void = { _ in }
    var onScreen: () -> Void = {}
    /// The viewer turned with a finger: to a wall, or back to the screen.
    var onTurn: (Place) -> Void = { _ in }

    /// No camera moves, for people who turn on Riduci movimento.
    var still = false
    var follows = true { didSet { if follows != oldValue { updateMotion() } } }
    var isRunning = false {
        didSet {
            guard isRunning != oldValue else { return }
            view?.isPaused = !isRunning
            last = CACurrentMediaTime()
            updateMotion()
            stage?.setNeedsLayout()
        }
    }

    fileprivate weak var view: MTKView?
    fileprivate weak var stage: HallStageView?
    private let engine: HallEngine
    private(set) var place: Place = .home

    private struct Card {
        let poster: Poster
        let side: Float
        let center: SIMD3<Float>
        let shape: HallEngine.Shape
        var art: MTLTexture?
        var tint = SIMD3<Float>(1, 0.9, 0.78)
        var lit: Float = 0.6
    }
    private struct Wall {
        var title = ""
        var cards: [Card] = []
        var sign: MTLTexture?
        var signShape: HallEngine.Shape?
        var middle: Float = 8
        var half: Float = 4
    }
    private var walls: [Float: Wall] = [-1: Wall(), 1: Wall()]

    // The picture on the screen, and the one waiting for the lights to dip.
    private var film: MTLTexture?, soft: MTLTexture
    private var showing: String?
    private var waiting: (film: MTLTexture?, light: PictureLight)?
    private var cells = PictureLight.dark.cells, goalCells = PictureLight.dark.cells
    private var screenOn: Float = 0

    private var house: Float = 0.24, dim: Float = 1, curtain: Float = 1, curtainGoal: Float = 1
    private var clock: Float = 0, last = CACurrentMediaTime()

    /// Where the camera stands and where the screen must fall on the display. The lens shift does the rest,
    /// so the screen stays a straight rectangle and the film can be laid exactly on it.
    private struct Pose {
        var v: SIMD8<Float>   // x, y, z, yaw, screen x, screen y, pin, -
    }
    private var pose = Pose(v: .zero), speed = SIMD8<Float>.zero, pace: Float = 4.6, placed = false
    private var slide: Float = 0, look: Float = 0, lean = SIMD2<Float>.zero, leanGoal = SIMD2<Float>.zero
    private var aspect: Float = 1.4
    private var eye = SIMD3<Float>.zero, shift = SIMD2<Float>.zero

    #if os(iOS)
    private let motion = CMMotionManager()
    #endif

    init?(curtainClosed: Bool = false) {
        guard let engine = HallEngine.shared,
              let soft = engine.texture(PictureLight.dark.pixels, width: PictureLight.width, height: PictureLight.height, mipmapped: false) else { return nil }
        self.engine = engine
        self.soft = soft
        super.init()
        if curtainClosed { curtain = 0; curtainGoal = 0; house = 0.5 }
    }

    // MARK: - What the app asks for

    /// Puts a picture on the screen. The room goes dark for an instant and takes the new light.
    func show(_ image: UIImage?, id: String, cut: Bool = false) {
        guard id != showing || (film == nil && waiting?.film == nil) else { return }
        showing = id
        let light = image.map { PictureLight($0) } ?? PictureLight.dark
        let texture = image.flatMap { engine.texture($0, width: 1280, height: 720) }
        waiting = (texture, light)
        if cut || film == nil { swap(); screenOn = cut ? 1 : 0 }
    }

    private func swap() {
        guard let next = waiting else { return }
        waiting = nil
        film = next.film
        goalCells = next.light.cells
        cells = goalCells
        if let texture = engine.texture(next.light.pixels, width: PictureLight.width, height: PictureLight.height, mipmapped: false) { soft = texture }
    }

    func openCurtain() { curtainGoal = 1; if still { curtain = 1 } }
    func closeCurtain() { curtain = 0; curtainGoal = 0 }

    func go(_ next: Place, pace: Float = 4.6, cut: Bool = false) {
        if next != place { slide = 0 }
        place = next
        look = 0
        self.pace = pace
        if cut || still { pose.v = target; speed = .zero; placed = true }
        if cut { house = houseGoal; dim = dimGoal }
    }

    static let posterWidth: Float = 2.3, posterHeight: Float = 3.45, posterY: Float = 3.95
    static let step: Float = 2.85, first: Float = 2.3
    static let wallLimit = 8

    func hang(_ posters: [Poster], title: String, on place: Place) {
        let side: Float = place == .left ? -1 : 1
        let posters = Array(posters.prefix(Self.wallLimit))
        let old = walls[side]?.cards ?? []
        guard old.map(\.poster) != posters || walls[side]?.title != title else { return }
        var wall = Wall()
        wall.title = title
        wall.half = Float(max(0, posters.count - 1)) * Self.step / 2
        wall.middle = Self.first + wall.half
        let right = HallPlan.right(side: side), normal = HallPlan.normal(side: side), up = SIMD3<Float>(0, 1, 0)
        for (i, poster) in posters.enumerated() {
            let at = Self.first + Float(i) * Self.step
            func spot(_ y: Float, _ out: Float) -> SIMD3<Float> { HallPlan.onWall(at, side: side, out: out, y: y) }
            let w = Self.posterWidth, h = Self.posterHeight, y = Self.posterY
            var m = HallMesh()
            m.quad(center: spot(y, 0.07), right: right * w, up: up * (h * 0.875), normal: normal)                                  // 0: halo
            m.box(center: spot(y, 0.1), right: right * (w / 2 + 0.08), up: up * (h / 2 + 0.08), out: normal * 0.08)                  // 6: frame
            m.quad(center: spot(y, 0.19), right: right * (w / 2), up: up * (h / 2), normal: normal)                                // 36: picture
            m.quad(center: spot(y - h / 2 - 0.24, 0.12), right: right * (w / 2), up: up * 0.035, normal: normal)                   // 42: bar
            let done = w * Float(max(0.01, poster.progress))
            m.quad(center: spot(y - h / 2 - 0.24, 0.14) - right * ((w - done) / 2), right: right * (done / 2), up: up * 0.035, normal: normal) // 48
            guard let buffer = engine.device.makeBuffer(bytes: m.values, length: m.values.count * 4) else { continue }
            var card = Card(poster: poster, side: side, center: spot(y, 0.19), shape: .init(buffer: buffer, count: m.count))
            if let same = old.first(where: { $0.poster.id == poster.id }) { card.art = same.art; card.tint = same.tint }
            wall.cards.append(card)
        }
        if !posters.isEmpty {
            wall.sign = signTexture(title)
            var m = HallMesh()
            m.quad(center: HallPlan.onWall(max(wall.middle, 4.2), side: side, out: 0.12, y: 6.3), right: right * 3.7, up: up * 0.45, normal: normal)
            wall.signShape = engine.device.makeBuffer(bytes: m.values, length: m.values.count * 4).map { .init(buffer: $0, count: 6) }
        }
        walls[side] = wall
    }

    func setArt(_ image: UIImage, for id: String) {
        guard let texture = engine.texture(image, width: 400, height: 600) else { return }
        let tint = PictureLight(image).tint.resolve(in: EnvironmentValues())
        for side in [Float(-1), 1] {
            for i in (walls[side]?.cards ?? []).indices where walls[side]?.cards[i].poster.id == id {
                walls[side]?.cards[i].art = texture
                walls[side]?.cards[i].tint = SIMD3(tint.red, tint.green, tint.blue)
            }
        }
    }

    func needsArt(_ id: String) -> Bool {
        walls.values.contains { $0.cards.contains { $0.poster.id == id && $0.art == nil } }
    }

    private func signTexture(_ text: String) -> MTLTexture? {
        let size = CGSize(width: 1184, height: 144)
        func write() {
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            let font = UIFont(name: Theme.titleFont, size: 112) ?? .systemFont(ofSize: 104, weight: .heavy)
            let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: UIColor.white, .paragraphStyle: style])
            let height = line.size().height
            line.draw(in: CGRect(x: 0, y: (size.height - height) / 2, width: size.width, height: height))
        }
        #if os(macOS)
        let image = NSImage(size: size, flipped: true) { _ in write(); return true }
        #else
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in write() }
        #endif
        return engine.texture(image, width: 1184, height: 144)
    }

    // MARK: - Camera

    private var side: Float? { place == .left ? -1 : place == .right ? 1 : nil }

    /// Width of the screen on the display (0...1) and its centre (-1...1) for the frontal places.
    private static func framing(_ place: Place, aspect a: Float) -> (width: Float, x: Float, y: Float) {
        let fit = min(1, 16 / 9 / a), wide = a > 1
        switch place {
        case .film: return wide ? (0.54, -0.4, 0.12) : (0.95, 0, 0.42)
        case .theatre: return wide ? (0.74 * fit, 0, 0.17) : (0.96, 0, 0.12)
        case .full: return (fit, 0, 0)
        default: return wide ? (min(0.6, 0.65 * fit), 0, 0.29) : (0.95, 0, 0.4)
        }
    }

    /// Where the screen falls right now, as fractions of the view, to lay the film on it.
    private func screenFrame(_ matrix: simd_float4x4) -> CGRect {
        func spot(_ x: Float, _ y: Float) -> CGPoint {
            let p = matrix * SIMD4(x, y, 0, 1)
            return CGPoint(x: CGFloat(1 + p.x / p.w) / 2, y: CGFloat(1 - p.y / p.w) / 2)
        }
        let a = spot(-HallPlan.screenWidth / 2, HallPlan.screenY + HallPlan.screenHeight / 2)
        let b = spot(HallPlan.screenWidth / 2, HallPlan.screenY - HallPlan.screenHeight / 2)
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    private var target: SIMD8<Float> {
        let wide = aspect > 1
        if let side, let wall = walls[side] {
            let at = HallPlan.onWall(wall.middle + slide, side: side, y: 0)
            let yaw = side * -0.98 + look, d: Float = wide ? 9.6 : 10.5
            return SIMD8(at.x + sin(yaw) * d, 3.9, at.z + cos(yaw) * d, yaw, 0, wide ? 0.06 : 0.1, 0, 0)
        }
        let f = Self.framing(place, aspect: aspect)
        let z = HallPlan.screenWidth / (2 * HallPlan.tangent * aspect * f.width)
        switch place {
        case .film: return SIMD8(wide ? 3.4 : 0, wide ? 4.2 : 4.4, z, wide ? 0.2 : 0, f.x, f.y, 1, 0)
        case .theatre: return SIMD8(0, 4.1, z, 0, f.x, f.y, 1, 0)
        case .full: return SIMD8(0, HallPlan.screenY, z, 0, 0, 0, 1, 0)
        default: return SIMD8(0, 4, z, look, f.x, f.y, 1, 0)
        }
    }

    private var houseGoal: Float {
        switch place { case .full: 0; case .theatre: 0.015; case .film: 0.12; case .left, .right: 0.32; case .home: curtainGoal == 0 ? 0.5 : 0.24 }
    }
    private var dimGoal: Float { place == .full ? 0 : 1 }

    private func moveCamera(_ dt: Float) -> simd_float4x4 {
        let goal = target
        if !placed {
            pose.v = goal
            speed = .zero
            placed = true
        } else {
            var left = min(dt, 0.1)
            while left > 0 {
                let h = min(left, 0.016)
                left -= h
                let pull = pace * pace * (goal - pose.v), brake = 2 * pace * speed
                speed += (pull - brake) * h
                pose.v += speed * h
            }
        }
        lean += (leanGoal - lean) * min(1, dt * 4)
        let free: Float = (still || place == .full || place == .theatre) ? 0 : 1
        let p = pose.v
        eye = SIMD3(p[0] + lean.x * 1.1 * free, p[1] + lean.y * 0.35 * free, p[2])
        let c = cos(p[3]), s = sin(p[3])
        // World to camera: move, then turn back by the yaw.
        let world = simd_float4x4(columns: (SIMD4(c, 0, s, 0), SIMD4(0, 1, 0, 0), SIMD4(-s, 0, c, 0),
                                            SIMD4(-(c * eye.x - s * eye.z), -eye.y, -(s * eye.x + c * eye.z), 1)))
        let f = 1 / HallPlan.tangent, middle = world * SIMD4<Float>(0, HallPlan.screenY, 0, 1), away = max(2, -middle.z)
        let pin = p[6]
        shift.x = pin * (f / aspect * middle.x / away - p[4]) - (1 - pin) * p[4]
        shift.y = pin * (f * middle.y / away - p[5]) - (1 - pin) * p[5]
        let near: Float = 0.1, farPlane: Float = 80
        let lens = simd_float4x4(columns: (SIMD4(f / aspect, 0, 0, 0), SIMD4(0, f, 0, 0),
                                           SIMD4(shift.x, shift.y, farPlane / (near - farPlane), -1),
                                           SIMD4(0, 0, near * farPlane / (near - farPlane), 0)))
        return lens * world
    }

    // MARK: - Fingers

    fileprivate func tapped(at point: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let x = Float(point.x / size.width) * 2 - 1, y = 1 - Float(point.y / size.height) * 2
        let f = 1 / HallPlan.tangent, yaw = pose.v[3]
        let d = SIMD3<Float>((x + shift.x) * aspect / f, (y + shift.y) / f, -1)
        let ray = SIMD3<Float>(d.x * cos(yaw) + d.z * sin(yaw), d.y, -d.x * sin(yaw) + d.z * cos(yaw))
        for card in walls.values.flatMap(\.cards) {
            let n = HallPlan.normal(side: card.side), facing = dot(ray, n)
            guard facing < -0.0001 else { continue }
            let hit = eye + ray * (dot(card.center - eye, n) / facing) - card.center
            if abs(dot(hit, HallPlan.right(side: card.side))) < Self.posterWidth / 2 + 0.1, abs(hit.y) < Self.posterHeight / 2 + 0.1 {
                onPoster(card.poster.id)
                return
            }
        }
        if ray.z < 0 {
            let hit = eye + ray * (-eye.z / ray.z)
            if abs(hit.x) < HallPlan.screenWidth / 2, abs(hit.y - HallPlan.screenY) < HallPlan.screenHeight / 2 { onScreen() }
        }
    }

    private var overshoot: Float = 0

    fileprivate func dragged(by dx: Float, total: Float) {
        if let side, let wall = walls[side] {
            let limit = max(0.5, wall.half + (aspect < 1 ? 1 : -1.2)), wish = slide - dx * side * 12
            slide = max(-limit, min(limit, wish))
            if wish < -limit { overshoot += abs(dx) }
            pace = 12
        } else if place == .home {
            look = max(-0.3, min(0.3, look + dx * 0.9))
            pace = 9
        }
    }

    fileprivate func dropped(total: Float) {
        pace = 4.6
        look = 0
        defer { overshoot = 0 }
        if side != nil {
            if overshoot > 0.12 { onTurn(.home) }
        } else if place == .home, abs(total) > 0.1 {
            let next: Place = total > 0 ? .left : .right
            if walls[next == .left ? -1 : 1]?.cards.isEmpty == false { onTurn(next) }
        }
    }

    // MARK: - Following the iPad in the hand

    #if os(iOS)
    private func updateMotion() {
        let wanted = isRunning && follows && !still && motion.isDeviceMotionAvailable
        if wanted, !motion.isDeviceMotionActive {
            motion.deviceMotionUpdateInterval = 1 / 30
            motion.startDeviceMotionUpdates()
        } else if !wanted, motion.isDeviceMotionActive {
            motion.stopDeviceMotionUpdates()
            leanGoal = .zero
        }
    }

    private func readMotion(_ dt: Float) {
        guard let rate = motion.deviceMotion?.rotationRate else { return }
        let x = Float(rate.x), y = Float(rate.y)
        // Turned around the axis that is vertical, or horizontal, for whoever is holding it.
        let turn: SIMD2<Float>
        switch view?.window?.windowScene?.effectiveGeometry.interfaceOrientation ?? .portrait {
        case .landscapeRight: turn = SIMD2(-x, y)
        case .landscapeLeft: turn = SIMD2(x, -y)
        case .portraitUpsideDown: turn = SIMD2(-y, -x)
        default: turn = SIMD2(y, x)
        }
        leanGoal += turn * dt * 2.2
        leanGoal *= max(0, 1 - dt * 0.7)   // whatever the angle, it comes back to the middle by itself
        leanGoal = simd_clamp(leanGoal, SIMD2(repeating: -1), SIMD2(repeating: 1))
    }

    private var isFollowing: Bool { motion.isDeviceMotionActive }
    #else
    private func updateMotion() {}
    private func readMotion(_ dt: Float) {}
    private let isFollowing = false
    #endif

    // MARK: - Drawing

    private struct FrameData {
        var viewProjection: simd_float4x4
        var eye: SIMD4<Float>
        var light: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        var place: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        var room: SIMD4<Float>
        var more: SIMD4<Float>
    }
    private struct ItemData { var color: SIMD4<Float>; var info: SIMD4<Float> = .zero }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let new = Float(size.width / size.height)
        if abs(new - aspect) > 0.01 { aspect = new; placed = false }
    }

    func draw(in view: MTKView) {
        guard isRunning, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let commands = engine.queue.makeCommandBuffer() else { return }
        let now = CACurrentMediaTime(), dt = Float(min(0.1, now - last))
        last = now
        clock += dt
        advance(dt)
        let matrix = moveCamera(dt)
        stage?.placeVideo(on: screenFrame(matrix), full: Self.framing(.full, aspect: aspect).width, theatre: Self.framing(.theatre, aspect: aspect).width)
        // Full speed while something moves, half when the room only breathes: the battery thanks.
        let moving = simd_length(speed.lowHalf) + simd_length(speed.highHalf) > 0.02 || waiting != nil || screenOn < 1 || curtain != curtainGoal
        let rate = moving || isFollowing ? 60 : 30
        if view.preferredFramesPerSecond != rate { view.preferredFramesPerSecond = rate }

        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encode(encoder, matrix)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    private func advance(_ dt: Float) {
        readMotion(dt)
        if waiting != nil {
            screenOn -= dt * 5
            if screenOn <= 0 { screenOn = 0; swap() }
        } else if film != nil {
            screenOn = min(1, screenOn + dt * 2.6)
        }
        for i in 0..<6 { cells[i] += (goalCells[i] - cells[i]) * min(1, dt * 5) }
        house += (houseGoal - house) * min(1, dt * 1.8)
        dim += (dimGoal - dim) * min(1, dt * 2.6)
        curtain = min(curtainGoal, curtain + dt / 2.4)
        for side in [Float(-1), 1] {
            guard var wall = walls[side] else { continue }
            let goal: Float = switch place { case .left, .right: 0.95; case .home: 0.6; case .film: 0.14; default: 0.08 }
            for i in wall.cards.indices { wall.cards[i].lit += (goal - wall.cards[i].lit) * min(1, dt * 6) }
            walls[side] = wall
        }
    }

    private func encode(_ encoder: MTLRenderCommandEncoder, _ matrix: simd_float4x4) {
        let flicker = still ? 1 : 1 + 0.05 * sin(clock * 1.7) + 0.03 * sin(clock * 4.1)
        func light(_ i: Int) -> SIMD4<Float> { SIMD4(cells[i] * flicker, 0) }
        func spot(_ i: Int) -> SIMD4<Float> { SIMD4(Float(i % 3 - 1) * 4, HallPlan.screenY + (i < 3 ? 1.7 : -1.7), 0.05, 0) }
        let c = curtain, open = c < 0.5 ? 4 * c * c * c : 1 - pow(-2 * c + 2, 3) / 2
        var frame = FrameData(viewProjection: matrix, eye: SIMD4(eye, 1),
                              light: (light(0), light(1), light(2), light(3), light(4), light(5)),
                              place: (spot(0), spot(1), spot(2), spot(3), spot(4), spot(5)),
                              room: SIMD4(house, dim, screenOn * min(1, open * 1.6), open), more: SIMD4(clock, eye.z - 1.7, still ? 0 : 1, 0))
        encoder.setCullMode(.none)
        encoder.setDepthStencilState(engine.depth)
        encoder.setVertexBytes(&frame, length: MemoryLayout<FrameData>.stride, index: 1)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<FrameData>.stride, index: 1)

        func use(_ kind: HallEngine.Kind) { if let p = engine.pipelines[kind] { encoder.setRenderPipelineState(p) } }
        func item(_ color: SIMD4<Float>, _ info: SIMD4<Float> = .zero) {
            var data = ItemData(color: color, info: info)
            encoder.setVertexBytes(&data, length: MemoryLayout<ItemData>.stride, index: 2)
            encoder.setFragmentBytes(&data, length: MemoryLayout<ItemData>.stride, index: 2)
        }
        func draw(_ shape: HallEngine.Shape, from start: Int = 0, count: Int? = nil, instances: Int = 1) {
            encoder.setVertexBuffer(shape.buffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: start, vertexCount: count ?? shape.count, instanceCount: instances)
        }

        if let film { use(.screen); encoder.setFragmentTexture(film, index: 0); draw(engine.screen) }
        use(.solid); item(SIMD4(0, 0, 0, 1)); draw(engine.masking)
        guard dim > 0.004 else { return }   // full screen: only the film is left

        use(.seat)
        encoder.setVertexBuffer(engine.seats, offset: 0, index: 3)
        draw(engine.seatBack, instances: engine.seatCount)
        encoder.setVertexBuffer(engine.arms, offset: 0, index: 3)
        draw(engine.armrest, instances: engine.seatCount)
        use(.curtain)
        for side in [Float(-1), 1] { item(.zero, SIMD4(side, 0, 0, 0)); draw(engine.curtain) }
        use(.wall); engine.walls.forEach { draw($0) }
        use(.front); draw(engine.front)
        use(.floor); encoder.setFragmentTexture(soft, index: 0); draw(engine.floor)
        use(.ceiling); draw(engine.ceiling)
        use(.solid); item(SIMD4(SIMD3(1.4, 1.1, 0.75) * house * dim, 1)); draw(engine.bulbs)

        let cards = walls.values.flatMap(\.cards)
        for card in cards {
            use(.solid)
            item(SIMD4(0.04, 0.024, 0.027, 1)); draw(card.shape, from: 6, count: 30)
            if card.poster.progress > 0 {
                item(SIMD4(SIMD3(0.23, 0.16, 0.16) * dim, 1)); draw(card.shape, from: 42, count: 6)
                item(SIMD4(card.tint * dim * min(1, card.lit + 0.3), 1)); draw(card.shape, from: 48, count: 6)
            }
            if let art = card.art {
                use(.card); item(SIMD4(SIMD3(repeating: card.lit * dim), 1)); encoder.setFragmentTexture(art, index: 0)
                draw(card.shape, from: 36, count: 6)
            }
        }
        encoder.setDepthStencilState(engine.depthReadOnly)
        use(.halo)
        for card in cards where card.art != nil { item(SIMD4(card.tint, card.lit * 0.34 * dim)); draw(card.shape, from: 0, count: 6) }
        use(.sign)
        let glow: Float = switch place { case .left, .right: 1; case .home: 0.5; default: 0.06 }
        for wall in walls.values {
            guard let sign = wall.sign, let shape = wall.signShape else { continue }
            encoder.setFragmentTexture(sign, index: 0)
            item(SIMD4(1, 0.945, 0.886, glow * dim)); draw(shape)
        }
    }
}

#if os(iOS)
/// The hall drawn by Metal, with the film (a normal video view) laid on its screen.
final class HallStageView: UIView {
    let metal: MTKView
    private let frameView = UIView()
    private let video: UIView?

    init(metal: MTKView, video: UIView?) {
        self.metal = metal
        self.video = video
        super.init(frame: .zero)
        backgroundColor = .black
        addSubview(metal)
        if let video {
            frameView.clipsToBounds = true
            frameView.isUserInteractionEnabled = false
            frameView.addSubview(video)
            addSubview(frameView)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        metal.frame = bounds
        // With the hall off, the film simply has the whole display.
        if metal.isPaused { placeVideo(on: CGRect(x: 0, y: 0, width: 1, height: 1), full: 1, theatre: 0) }
    }

    /// The video always keeps the size of the display and is only scaled, so VLC never has to resize while the camera moves.
    /// Near full screen the window opens up to the edges: films taller than 16:9 must not be cut.
    func placeVideo(on frame: CGRect, full: Float, theatre: Float) {
        guard let video, bounds.width > 0 else { return }
        let share = max(0, min(1, (Float(frame.width) - theatre) / max(0.001, full - theatre)))
        let size = bounds.size, scale = max(0.01, frame.width / CGFloat(full))
        let onScreen = CGRect(x: frame.minX * size.width, y: frame.minY * size.height, width: frame.width * size.width, height: frame.height * size.height)
        let open = CGFloat(share * share * share)
        let rect = CGRect(x: onScreen.minX * (1 - open), y: onScreen.minY * (1 - open),
                          width: onScreen.width + (size.width - onScreen.width) * open,
                          height: onScreen.height + (size.height - onScreen.height) * open)
        frameView.frame = rect
        if video.bounds.size != size { video.transform = .identity; video.bounds.size = size }
        video.center = CGPoint(x: onScreen.midX - rect.minX, y: onScreen.midY - rect.minY)
        video.transform = CGAffineTransform(scaleX: scale, y: scale)
    }
}

/// The 3D hall as a SwiftUI view.
struct HallView: UIViewRepresentable {
    let hall: Hall
    var video: UIView? = nil

    func makeCoordinator() -> Coordinator { Coordinator(hall) }

    func makeUIView(context: Context) -> HallStageView {
        let view = MTKView(frame: .zero, device: HallEngine.shared?.device)
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.sampleCount = 4
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.backgroundColor = .black
        view.preferredFramesPerSecond = 60
        view.delegate = hall
        view.isPaused = !hall.isRunning
        view.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap)))
        view.addGestureRecognizer(UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan)))
        let stage = HallStageView(metal: view, video: video)
        hall.view = view
        hall.stage = stage
        return stage
    }

    func updateUIView(_ view: HallStageView, context: Context) {}

    static func dismantleUIView(_ view: HallStageView, coordinator: Coordinator) {
        view.metal.isPaused = true
        view.metal.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject {
        let hall: Hall
        private var before: CGFloat = 0
        init(_ hall: Hall) { self.hall = hall }

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let view = g.view else { return }
            hall.tapped(at: g.location(in: view), in: view.bounds.size)
        }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            guard let view = g.view, view.bounds.width > 0 else { return }
            let x = g.translation(in: view).x, width = view.bounds.width
            switch g.state {
            case .began: before = x
            case .changed: hall.dragged(by: Float((x - before) / width), total: Float(x / width)); before = x
            case .ended, .cancelled, .failed: hall.dropped(total: Float(x / width))
            default: break
            }
        }
    }
}
#else
/// The hall drawn by Metal, with the film laid on its screen. A Mac cannot scale the video view: it changes size with the screen.
final class HallStageView: UIView {
    let metal: MTKView
    weak var hall: Hall?
    private let frameView = UIView()
    private let video: UIView?
    private var pressed: NSPoint?
    private var dragged = false
    private var before: CGFloat = 0
    private var scrolled: CGFloat = 0
    private var scrolling = false

    init(metal: MTKView, video: UIView?) {
        self.metal = metal
        self.video = video
        super.init(frame: .zero)
        backgroundColor = .black
        addSubview(metal)
        if let video {
            frameView.clipsToBounds = true
            frameView.isUserInteractionEnabled = false
            frameView.addSubview(video)
            addSubview(frameView)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        metal.frame = bounds
        // With the hall off, the film simply has the whole window.
        if metal.isPaused { placeVideo(on: CGRect(x: 0, y: 0, width: 1, height: 1), full: 1, theatre: 0) }
    }

    /// Near full screen the picture opens up to the edges: films taller than 16:9 must not be cut.
    func placeVideo(on frame: CGRect, full: Float, theatre: Float) {
        guard let video, bounds.width > 0 else { return }
        let share = max(0, min(1, (Float(frame.width) - theatre) / max(0.001, full - theatre)))
        let size = bounds.size, open = CGFloat(share * share * share)
        let screen = CGRect(x: frame.minX * size.width, y: frame.minY * size.height, width: frame.width * size.width, height: frame.height * size.height)
        let rect = CGRect(x: screen.minX * (1 - open), y: screen.minY * (1 - open),
                          width: screen.width + (size.width - screen.width) * open,
                          height: screen.height + (size.height - screen.height) * open).integral
        guard frameView.frame != rect || video.frame.size != rect.size else { return }
        frameView.frame = rect
        video.frame = CGRect(origin: .zero, size: rect.size)
    }

    // MARK: Mouse and trackpad

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        pressed = convert(event.locationInWindow, from: nil)
        before = pressed?.x ?? 0
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed, bounds.width > 0 else { return }
        let x = convert(event.locationInWindow, from: nil).x
        if !dragged, abs(x - pressed.x) < 6 { return }
        dragged = true
        hall?.dragged(by: Float((x - before) / bounds.width), total: Float((x - pressed.x) / bounds.width))
        before = x
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = pressed, bounds.width > 0 else { return }
        pressed = nil
        let point = convert(event.locationInWindow, from: nil)
        if dragged { hall?.dropped(total: Float((point.x - start.x) / bounds.width)) } else { hall?.tapped(at: point, in: bounds.size) }
    }

    /// Two fingers on the trackpad turn the head like a finger on the iPad.
    override func scrollWheel(with event: NSEvent) {
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty, bounds.width > 0 else { return }
        if event.phase == .began { scrolled = 0; scrolling = true }
        guard scrolling else { return }
        if event.phase == .ended || event.phase == .cancelled {
            scrolling = false
            hall?.dropped(total: Float(scrolled / bounds.width))
        } else {
            scrolled += event.scrollingDeltaX
            hall?.dragged(by: Float(event.scrollingDeltaX / bounds.width), total: Float(scrolled / bounds.width))
        }
    }
}

/// The 3D hall as a SwiftUI view.
struct HallView: NSViewRepresentable {
    let hall: Hall
    var video: UIView? = nil

    func makeNSView(context: Context) -> HallStageView {
        let view = MTKView(frame: .zero, device: HallEngine.shared?.device)
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.sampleCount = 4
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.preferredFramesPerSecond = 60
        view.delegate = hall
        view.isPaused = !hall.isRunning
        let stage = HallStageView(metal: view, video: video)
        stage.hall = hall
        hall.view = view
        hall.stage = stage
        return stage
    }

    func updateNSView(_ view: HallStageView, context: Context) {}

    static func dismantleNSView(_ view: HallStageView, coordinator: ()) {
        view.metal.isPaused = true
        view.metal.delegate = nil
    }
}
#endif
