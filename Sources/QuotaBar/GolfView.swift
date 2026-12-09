import AppKit

extension NSTouchBarItem.Identifier {
    static let golfStrip = NSTouchBarItem.Identifier("com.uselesssoso.quotabar.golf")
}

/// Fingertip golf (0.1.6). A direct port of the web prototype `fingertip-golf.html`.
///
/// The simulation runs in the prototype's own units: the strip is 60 units tall (so a ball has
/// radius 10, the hole radius 13, and the emoji fonts are 34 and 26). One unit is `bounds.height / 60`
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

    private var emojiUnit: CGFloat = 0
    private var holeText = NSAttributedString()
    private var flagText = NSAttributedString()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        allowedTouchTypes = [.direct]
        wantsRestingTouches = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 1030, height: 30) }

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

    private func syncGeometry() {
        guard bounds.height > 0, bounds.width > Self.toggleWidth + 40 else { return }
        let newWidth = (bounds.width - Self.toggleWidth) / unit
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
        }
    }

    private func moveHole() {
        holeX = 200 + CGFloat.random(in: 0..<1) * max(1, fieldWidth - 400)
        holeY = 16 + CGFloat.random(in: 0..<1) * 28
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
        touch.location(in: self).x >= bounds.width - Self.toggleWidth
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

    private func emojiFont(size: CGFloat) -> NSFont {
        NSFont(name: "AppleColorEmoji", size: size) ?? NSFont.systemFont(ofSize: size)
    }

    private func refreshEmoji(unit u: CGFloat) {
        guard emojiUnit != u else { return }
        emojiUnit = u
        holeText = NSAttributedString(string: "\u{1F573}\u{FE0F}", attributes: [.font: emojiFont(size: 34 * u)])
        flagText = NSAttributedString(string: "\u{1F6A9}", attributes: [.font: emojiFont(size: 26 * u)])
    }

    private func drawCentered(_ text: NSAttributedString, x: CGFloat, y: CGFloat) {
        let size = text.size()
        text.draw(at: NSPoint(x: x - size.width / 2, y: y - size.height / 2))
    }

    override func draw(_ dirtyRect: NSRect) {
        syncGeometry()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(NSColor.black.cgColor)
        context.fill(bounds)
        guard ready else { return }

        let u = unit
        refreshEmoji(unit: u)
        drawCentered(holeText, x: holeX * u, y: (holeY + 4) * u)
        drawCentered(flagText, x: (holeX + 9) * u, y: (holeY - 12) * u)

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
