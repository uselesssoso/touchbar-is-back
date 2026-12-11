import AppKit

extension NSTouchBarItem.Identifier {
    static let golfStrip = NSTouchBarItem.Identifier("com.uselesssoso.quotabar.golf")
}

/// Fingertip golf (0.1.6). A direct port of the web prototype `fingertip-golf.html`.
///
/// The simulation runs in the prototype's own units: the strip is 60 units tall (so a ball has
/// radius 10, the hole radius 13, and the ⛳️ emoji font is 32). One unit is `bounds.height / 60`
/// points, so on the real 30 pt strip everything is drawn at half size, the same proportions the
/// prototype has on its 2170 x 60 canvas. Velocities are units per 60 fps frame, exactly as in the JS.
///
/// The right-most `toggleWidth` points are a hidden switch back to the quota strips. The play field
/// ends where that zone starts, so no ball can ever sit under it.
final class GolfView: NSView {
    /// Called (on tap in the hidden zone) to go back to the quota strips.
    var onToggleTap: (() -> Void)?

    static let toggleWidth: CGFloat = 40

    // MARK: Constants from the prototype

    private static let H: CGFloat = 60
    private static let R: CGFloat = 10
    private static let holeRadius: CGFloat = 13
    private static let friction: CGFloat = 0.986
    private static let restitution: CGFloat = 0.9
    private static let protoWidth: CGFloat = 2170
    private static let startPositions: [(CGFloat, CGFloat)] = [(360, 24), (760, 38), (1090, 20), (1560, 36), (1900, 24)]
    private static let colors: [NSColor] = [
        GolfView.hex(0xE7E2DA), GolfView.hex(0xC4BEB4), GolfView.hex(0xF4F1EB), GolfView.hex(0xA9A39A), GolfView.hex(0xD5CFC6)
    ]

    private static func hex(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255.0,
                green: CGFloat((rgb >> 8) & 0xFF) / 255.0,
                blue: CGFloat(rgb & 0xFF) / 255.0,
                alpha: 1)
    }

    // MARK: State

    private struct Ball {
        var x: CGFloat
        var y: CGFloat
        var vx: CGFloat = 0
        var vy: CGFloat = 0
        var color: NSColor
        var squash: CGFloat = 0
        var angle: CGFloat = 0
        var fade: CGFloat = 1
        var sink: CGFloat = 0
        var gone = false
        var wait: CGFloat = 0
    }

    private struct Sample {
        var x: CGFloat
        var y: CGFloat
        var t: TimeInterval
    }

    private struct Drag {
        var ball: Int
        var id: any NSObjectProtocol
        var samples: [Sample]
    }

    private var balls: [Ball] = []
    private var holeX: CGFloat = 0
    private var holeY: CGFloat = 30
    private var fieldWidth: CGFloat = 0   // play field width in units
    private var ready = false

    private var drag: Drag?
    private var toggleTouchID: (any NSObjectProtocol)?

    private var timer: Timer?
    private var lastTick: TimeInterval = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        allowedTouchTypes = [.direct]
        wantsRestingTouches = false
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Keep the item inside the visible stretch even if the bar tries to give it 1030 pt.
        let cap = widthAnchor.constraint(lessThanOrEqualToConstant: 620)
        cap.priority = .required
        cap.isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    // 1030 pt is wider than the Touch Bar area left beside the system close box and the
    // Control Strip, so the right part of the strip was clipped: two of the five balls and
    // the hidden switch back to the quota bar sat off-screen. A small preferred width plus
    // low compression resistance lets the item shrink to the space that is actually visible.
    override var intrinsicContentSize: NSSize { NSSize(width: 480, height: 30) }

    private var unit: CGFloat { bounds.height / Self.H }

    // MARK: Lifecycle

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopTimer()
        } else if isActive {
            startTimer()
        }
    }

    override func layout() {
        super.layout()
        syncGeometry()
    }

    /// Called when golf mode is switched off: stop animating while hidden.
    func sleep() {
        stopTimer()
        drag = nil
        toggleTouchID = nil
    }

    /// Called when golf mode is switched on.
    func wake() {
        syncGeometry()
        needsDisplay = true
        if isActive { startTimer() }
    }

    // MARK: Geometry

    /// Width of the strip that is actually on screen, in points. The item can be laid out
    /// wider than the visible Touch Bar and clipped; the play field and the switch must stay
    /// inside the visible part.
    private var visibleWidth: CGFloat {
        let visible = visibleRect.width
        if visible > Self.toggleWidth + 40, visible < bounds.width - 0.5 {
            return visible
        }
        return bounds.width
    }

    private func syncGeometry() {
        guard bounds.height > 0, visibleWidth > Self.toggleWidth + 40 else { return }
        let newWidth = (visibleWidth - Self.toggleWidth) / unit
        if !ready {
            fieldWidth = newWidth
            balls = Self.startPositions.enumerated().map { index, p in
                Ball(x: p.0 * newWidth / Self.protoWidth, y: p.1, color: Self.colors[index % Self.colors.count])
            }
            holeX = 1300 * newWidth / Self.protoWidth
            holeY = 30
            ready = true
        } else if abs(newWidth - fieldWidth) > 0.01 {
            let factor = newWidth / fieldWidth
            for i in balls.indices { balls[i].x *= factor }
            holeX *= factor
            fieldWidth = newWidth
            for i in balls.indices {
                balls[i].x = min(max(balls[i].x, Self.R), max(Self.R, fieldWidth - Self.R))
            }
            holeX = min(max(holeX, 40), max(40, fieldWidth - 40))
        }
    }

    private func moveHole() {
        holeX = 200 + CGFloat.random(in: 0..<1) * max(1, fieldWidth - 400)
        holeY = 26 + CGFloat.random(in: 0..<1) * 18
    }

    // MARK: Animation

    private var isActive: Bool {
        balls.contains { $0.gone || $0.sink > 0 || $0.fade < 1 || $0.vx != 0 || $0.vy != 0 || $0.squash > 0 }
    }

    private func startTimer() {
        guard timer == nil else { return }
        lastTick = ProcessInfo.processInfo.systemUptime
        let t = Timer(timeInterval: 1.0 / 60.0, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    @objc private func tick() {
        guard ready else { stopTimer(); return }
        let now = ProcessInfo.processInfo.systemUptime
        let k = min(3, CGFloat(now - lastTick) / (1.0 / 60.0))
        lastTick = now
        for _ in 0..<6 { step(k / 6) }
        needsDisplay = true
        if !isActive { stopTimer() }
    }

    private func step(_ k: CGFloat) {
        let R = Self.R
        let W = fieldWidth
        let H = Self.H
        let E = Self.restitution

        for i in balls.indices {
            if balls[i].gone {
                balls[i].wait -= k
                if balls[i].wait <= 0 {
                    balls[i].gone = false
                    balls[i].fade = 0
                    balls[i].x = Bool.random() ? R + 2 : W - R - 2
                    balls[i].y = R + CGFloat.random(in: 0..<1) * (H - 2 * R)
                    balls[i].vx = 0
                    balls[i].vy = 0
                    balls[i].sink = 0
                }
                continue
            }
            if balls[i].sink > 0 {
                balls[i].sink += k / 14
                balls[i].x += (holeX - balls[i].x) * 0.25 * k
                balls[i].y += (holeY - balls[i].y) * 0.25 * k
                if balls[i].sink >= 1 {
                    balls[i].gone = true
                    balls[i].wait = 90   // 1.5 s at 60 fps
                    moveHole()
                }
                continue
            }
            if balls[i].fade < 1 {
                balls[i].fade = min(1, balls[i].fade + k / 30)
            }
            do {
                let dx = balls[i].x - holeX
                let dy = balls[i].y - holeY
                let d = hypot(dx, dy)
                let speed = hypot(balls[i].vx, balls[i].vy)
                if d < Self.holeRadius - 2 && speed < 9 {
                    balls[i].sink = 0.001
                    balls[i].vx = 0
                    balls[i].vy = 0
                    continue
                } else if d < Self.holeRadius && speed < 14 {
                    balls[i].vx -= dx * 0.02 * k
                    balls[i].vy -= dy * 0.02 * k
                }
            }
            balls[i].x += balls[i].vx * k
            balls[i].y += balls[i].vy * k
            let f = pow(Self.friction, k)
            balls[i].vx *= f
            balls[i].vy *= f
            if hypot(balls[i].vx, balls[i].vy) < 0.03 {
                balls[i].vx = 0
                balls[i].vy = 0
            }
            if balls[i].x < R {
                balls[i].x = R
                balls[i].vx = -balls[i].vx * E
                balls[i].squash = min(1, abs(balls[i].vx) / 15)
                balls[i].angle = 0
            }
            if balls[i].x > W - R {
                balls[i].x = W - R
                balls[i].vx = -balls[i].vx * E
                balls[i].squash = min(1, abs(balls[i].vx) / 15)
                balls[i].angle = 0
            }
            if balls[i].y < R {
                balls[i].y = R
                balls[i].vy = -balls[i].vy * E
                balls[i].squash = min(1, abs(balls[i].vy) / 15)
                balls[i].angle = .pi / 2
            }
            if balls[i].y > H - R {
                balls[i].y = H - R
                balls[i].vy = -balls[i].vy * E
                balls[i].squash = min(1, abs(balls[i].vy) / 15)
                balls[i].angle = .pi / 2
            }
            balls[i].squash *= pow(0.8, k)
            if balls[i].squash < 0.002 { balls[i].squash = 0 }
        }

        // Equal-mass elastic collisions.
        for i in 0..<balls.count {
            for j in (i + 1)..<balls.count {
                if balls[i].gone || balls[j].gone || balls[i].sink > 0 || balls[j].sink > 0 { continue }
                let dx = balls[j].x - balls[i].x
                let dy = balls[j].y - balls[i].y
                let d = hypot(dx, dy)
                guard d > 0, d < 2 * R else { continue }
                let nx = dx / d
                let ny = dy / d
                let overlap = (2 * R - d) / 2
                balls[i].x -= nx * overlap
                balls[i].y -= ny * overlap
                balls[j].x += nx * overlap
                balls[j].y += ny * overlap
                let rv = (balls[i].vx - balls[j].vx) * nx + (balls[i].vy - balls[j].vy) * ny
                if rv > 0 {
                    let J = rv * (1 + E) / 2
                    balls[i].vx -= J * nx
                    balls[i].vy -= J * ny
                    balls[j].vx += J * nx
                    balls[j].vy += J * ny
                    let s = min(1, rv / 15)
                    let angle = atan2(ny, nx)
                    balls[i].squash = max(balls[i].squash, s)
                    balls[j].squash = max(balls[j].squash, s)
                    balls[i].angle = angle
                    balls[j].angle = angle
                }
            }
        }
    }

    // MARK: Touch

    private func unitPoint(_ touch: NSTouch) -> CGPoint {
        let p = touch.location(in: self)
        return CGPoint(x: p.x / unit, y: p.y / unit)
    }

    private func inToggleZone(_ touch: NSTouch) -> Bool {
        touch.location(in: self).x >= visibleWidth - Self.toggleWidth
    }

    override func touchesBegan(with event: NSEvent) {
        guard ready, drag == nil, toggleTouchID == nil else { return }
        for touch in event.touches(matching: .began, in: self) {
            if inToggleZone(touch) {
                toggleTouchID = touch.identity
                return
            }
            let p = unitPoint(touch)
            var best: Int?
            for i in balls.indices where !balls[i].gone && !(balls[i].sink > 0) {
                if best == nil || abs(balls[i].x - p.x) < abs(balls[best!].x - p.x) { best = i }
            }
            if let best, abs(balls[best].x - p.x) < Self.R * 4 {
                drag = Drag(ball: best, id: touch.identity, samples: [Sample(x: p.x, y: p.y, t: event.timestamp)])
                return
            }
        }
    }

    override func touchesMoved(with event: NSEvent) {
        guard var current = drag else { return }
        for touch in event.touches(matching: .moved, in: self) where touch.identity.isEqual(current.id) {
            let p = unitPoint(touch)
            current.samples.append(Sample(x: p.x, y: p.y, t: event.timestamp))
            current.samples.removeAll { event.timestamp - $0.t >= 0.08 }
            drag = current
            return
        }
    }

    override func touchesEnded(with event: NSEvent) {
        if let id = toggleTouchID {
            for touch in event.touches(matching: .ended, in: self) where touch.identity.isEqual(id) {
                toggleTouchID = nil
                if inToggleZone(touch) { onToggleTap?() }
                return
            }
        }
        guard var current = drag else { return }
        for touch in event.touches(matching: .ended, in: self) where touch.identity.isEqual(current.id) {
            let p = unitPoint(touch)
            current.samples.append(Sample(x: p.x, y: p.y, t: event.timestamp))
            current.samples.removeAll { event.timestamp - $0.t >= 0.08 }
            drag = nil
            flick(ball: current.ball, samples: current.samples)
            return
        }
    }

    override func touchesCancelled(with event: NSEvent) {
        drag = nil
        toggleTouchID = nil
    }

    private func flick(ball index: Int, samples: [Sample]) {
        guard index < balls.count, !balls[index].gone, !(balls[index].sink > 0),
              let a = samples.first, let z = samples.last else { return }
        var dt = CGFloat(z.t - a.t) * 1000          // milliseconds, like the prototype
        if dt <= 0 { dt = 16 }
        let vx = max(-80, min(80, (z.x - a.x) / dt * 16.7))
        var vy = (z.y - a.y) / dt * 16.7 * 3
        if abs(vy) < abs(vx) * 0.15 {
            vy = (Bool.random() ? -1 : 1) * abs(vx) * (0.2 + CGFloat.random(in: 0..<1) * 0.3)
        }
        balls[index].vx = vx
        balls[index].vy = max(-40, min(40, vy))
        if isActive { startTimer() }
    }

    // MARK: Drawing

    // Web course look (fingertip-golf): textured fairway, rough on the long edges,
    // an olive green around the cup, and the Noto ⛳️ image with its cup on the hole.
    private static let tileU: CGFloat = 120
    private static let roughBand: CGFloat = 0.08 * H * 1.6
    private static let greenR: CGFloat = 15
    // Web proportion is ~10.6 units, which is only a few pixels on the 30 pt strip and reads as a speck.
    // 36 units keeps the Noto red flag and lime green readable without clipping when the cup is high (holeY >= 26).
    private static let flagBox: CGFloat = 36
    private static let flagCupFX: CGFloat = 66.76 / 128
    private static let flagCupFY: CGFloat = 87.33 / 128

    private lazy var fairwayTile = Self.bundledImage("golf-fairway")
    private lazy var roughTile = Self.bundledImage("golf-rough")
    private lazy var greenTile = Self.bundledImage("golf-green")
    private lazy var flagImage = Self.bundledImage("golf-flag")

    private static func bundledImage(_ name: String) -> NSImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }

    private static func imul(_ a: UInt32, _ b: UInt32) -> UInt32 { a &* b }

    private static func hash2(_ i: Int, _ j: Int, _ salt: Int) -> CGFloat {
        var h = imul(UInt32(bitPattern: Int32(truncatingIfNeeded: i)), 374761393)
        h ^= imul(UInt32(bitPattern: Int32(truncatingIfNeeded: j)), 668265263)
        h ^= imul(UInt32(bitPattern: Int32(truncatingIfNeeded: salt)), 2246822519)
        h = imul(h ^ (h >> 13), 1274126177)
        return CGFloat(h ^ (h >> 16)) / 4294967296
    }

    private static func vnoise(_ x: CGFloat, _ y: CGFloat, _ salt: Int) -> CGFloat {
        let i = floor(x), j = floor(y)
        var fx = x - i, fy = y - j
        fx = fx * fx * (3 - 2 * fx); fy = fy * fy * (3 - 2 * fy)
        let ii = Int(i), jj = Int(j)
        let a = hash2(ii, jj, salt), b = hash2(ii + 1, jj, salt)
        let c = hash2(ii, jj + 1, salt), d = hash2(ii + 1, jj + 1, salt)
        return (a + (b - a) * fx) * (1 - fy) + (c + (d - c) * fx) * fy
    }

    private func drawTiled(_ image: NSImage?, unit u: CGFloat) {
        guard let image else { return }
        let tileW = Self.tileU * u
        let tileH = Self.H * u
        var x: CGFloat = 0
        let hints: [NSImageRep.HintKey: Any] = [.interpolation: NSImageInterpolation.none.rawValue]
        while x < bounds.width {
            image.draw(in: NSRect(x: x, y: 0, width: tileW, height: tileH),
                       from: .zero, operation: .copy, fraction: 1,
                       respectFlipped: true, hints: hints)
            x += tileW
        }
    }

    private func drawCourse(unit u: CGFloat) {
        let context = NSGraphicsContext.current?.cgContext
        context?.setFillColor(NSColor(srgbRed: 21/255, green: 21/255, blue: 21/255, alpha: 1).cgColor)
        context?.fill(bounds)
        drawTiled(fairwayTile, unit: u)

        let rw = Self.roughBand * u
        for side in 0...1 {
            let band = side == 0
                ? NSRect(x: 0, y: 0, width: bounds.width, height: rw)
                : NSRect(x: 0, y: bounds.height - rw, width: bounds.width, height: rw)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: band).addClip()
            drawTiled(roughTile, unit: u)
            // Fade the inner edge of the rough back into the fairway, outer edge stays rough.
            let inner = side == 0 ? NSPoint(x: 0, y: rw) : NSPoint(x: 0, y: bounds.height - rw)
            let outer = side == 0 ? NSPoint(x: 0, y: 0) : NSPoint(x: 0, y: bounds.height)
            let dark = NSColor(srgbRed: 21/255, green: 21/255, blue: 21/255, alpha: 0.85)
            let clear = NSColor(srgbRed: 21/255, green: 21/255, blue: 21/255, alpha: 0)
            if let gradient = NSGradient(starting: dark, ending: clear) {
                gradient.draw(from: inner, to: outer, options: [])
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        // Olive green around the cup. Shape matches the web blob for hole 1.
        let path = NSBezierPath()
        let gn = 28
        for i in 0...gn {
            let a = CGFloat(i) / CGFloat(gn) * .pi * 2
            let k = 0.82 + 0.3 * Self.vnoise(cos(a) * 1.6 + 3.1, sin(a) * 1.6, 51)
            let x = (holeX + cos(a) * Self.greenR * k) * u
            let y = (holeY + sin(a) * Self.greenR * k * 0.9) * u
            let pt = NSPoint(x: x, y: y)
            if i == 0 { path.move(to: pt) } else { path.line(to: pt) }
        }
        path.close()
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        drawTiled(greenTile, unit: u)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawFlag(unit u: CGFloat) {
        let box = Self.flagBox * u
        let rect = NSRect(x: holeX * u - Self.flagCupFX * box,
                          y: holeY * u - Self.flagCupFY * box,
                          width: box, height: box)
        if let flagImage {
            let hints: [NSImageRep.HintKey: Any] = [.interpolation: NSImageInterpolation.high.rawValue]
            flagImage.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                           respectFlipped: true, hints: hints)
            return
        }
        // Fallback only if the bundled Noto flag is missing.
        let text = NSAttributedString(string: "\u{26F3}\u{FE0F}", attributes: [
            .font: NSFont(name: "AppleColorEmoji", size: 32 * u) ?? NSFont.systemFont(ofSize: 32 * u)
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: holeX * u - size.width / 2, y: (holeY - 9) * u - size.height / 2))
    }

    override func draw(_ dirtyRect: NSRect) {
        syncGeometry()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let u = unit
        drawCourse(unit: u)
        guard ready else { return }
        drawFlag(unit: u)

        for ball in balls where !ball.gone {
            let scale: CGFloat = ball.sink > 0 ? max(0, 1 - ball.sink) : 1
            let alpha = ball.fade * (ball.sink > 0 ? 1 - ball.sink * 0.6 : 1)
            let rx = Self.R * scale * (1 - 0.1 * ball.squash) * u
            let ry = Self.R * scale * (1 + 0.06 * ball.squash) * u
            context.saveGState()
            context.setAlpha(max(0, min(1, alpha)))
            context.translateBy(x: ball.x * u, y: ball.y * u)
            context.rotate(by: ball.angle)
            context.setFillColor(ball.color.cgColor)
            context.fillEllipse(in: CGRect(x: -rx, y: -ry, width: 2 * rx, height: 2 * ry))
            context.restoreGState()
        }
    }
}
