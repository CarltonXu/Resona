// GooPetView.swift — Tako-style goo soft-body pet, Resona colours.
//
// Third pet iteration (Carlton, 2026-12-24): form and motion follow
// the goo approach of Tako (github.com/JoeSangAI/Tako, MIT) — one
// liquid blob: body, legs and attach strands drawn into a single
// layer that is gaussian-blurred and alpha-thresholded so every
// part fuses like liquid; a 28-point spring skin; strands that
// probe out one by one when sticking to a window and snap back
// when torn off; face sloshing inside the body. Written from that
// approach for Resona (indigo body, cyan glowing headphone fused
// into the goo as the state indicator), adapted under Tako's MIT
// licence — see NOTICE for the copyright and licence text.
// Behaviour rules (never crawl while recording, activity switch,
// attach perception) stay in OctopusPetController / PresentationCore.

import AppKit
import QuartzCore
import SwiftUI

struct GooPetState: Equatable {
    var behaviour: PetBehaviour = .idle
    var isRecording = false
    var isPaused = false
    var isThinking = false
    var isWhispering = false
    var hasSprout = false
    var isHovered = false
    var isDropTargeted = false
    var isPatting = false
    var hasUpdate = false
    var isWatching = false
    var attachedEdge: AttachEdge? = nil
    var gazeOffset: CGSize = .zero
    var squash: Double = 1
    var tentacleLagX: Double = 0
    var faceSlosh: CGSize = .zero
    var crawlPhase: Double = 0
    var level: Double = 0
}

struct GooPetRepresentable: NSViewRepresentable {
    var state: GooPetState

    func makeNSView(context: Context) -> GooPetView {
        let view = GooPetView()
        view.apply(state)
        return view
    }

    func updateNSView(_ nsView: GooPetView, context: Context) {
        nsView.apply(state)
    }

    /// Fixed sprite size: never let SwiftUI negotiate this view's
    /// size (negotiation inside a hosting panel can re-enter the
    /// window's constraint update pass).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: GooPetView,
                      context: Context) -> CGSize? {
        CGSize(width: OctopusPetController.spriteWidth,
               height: OctopusPetController.spriteHeight)
    }
}

final class GooPetView: NSView {
    // Palette: indigo goo, cyan resonance headphone.
    private static let goo = NSColor(srgbRed: 0.20, green: 0.17, blue: 0.72, alpha: 1).cgColor
    private static let gooDark = NSColor(srgbRed: 0.10, green: 0.08, blue: 0.42, alpha: 1).cgColor
    private static let cyan = NSColor(srgbRed: 0.30, green: 0.92, blue: 1.0, alpha: 1).cgColor
    private static let ink = NSColor(srgbRed: 0.05, green: 0.04, blue: 0.22, alpha: 1).cgColor

    private let ground = CAShapeLayer()
    private let liquid = CALayer()          // indigo goo: body+legs+strands
    private let bodyLayer = CAShapeLayer()
    private let legsLayer = CAShapeLayer()
    private let strandLayers = (0..<3).map { _ in CAShapeLayer() }
    private let cyanLiquid = CALayer()      // headphone, fused the same way
    private let bandLayer = CAShapeLayer()
    private let cupL = CAShapeLayer(), cupR = CAShapeLayer()
    private let shade = CAGradientLayer()
    private let shadeMask = CALayer()
    private let shadeBody = CAShapeLayer(), shadeLegs = CAShapeLayer()
    private let gloss = CAShapeLayer()
    private let eyeL = CAShapeLayer(), eyeR = CAShapeLayer()
    private let pupilL = CAShapeLayer(), pupilR = CAShapeLayer()
    private let sparkL = CAShapeLayer(), sparkR = CAShapeLayer()
    private let lidL = CAShapeLayer(), lidR = CAShapeLayer()
    private let blushL = CAShapeLayer(), blushR = CAShapeLayer()
    private let mouth = CAShapeLayer()
    private let sprout = CAShapeLayer()
    private let badge = CAShapeLayer()
    private let zLayer = CATextLayer()

    private var state = GooPetState()
    private var skin: GooSkin?
    private var strands = GooStrands()
    private var clock: Double = 0
    private var lastTick: CFTimeInterval = 0
    private var displayLink: CADisplayLink?
    private var blinkUntil: Double = 0
    private var nextBlink: Double = 2.4
    private var sproutPop: Double = 0
    private var sproutPopV: Double = 0
    private var gaze = PetPoint.zero
    private var wasWatching = false
    private var wasPatting = false

    private var center: PetPoint {
        PetPoint(x: Double(bounds.midX), y: Double(bounds.height) * 0.40)
    }
    private let radius: Double = 30

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        let root = layer!
        root.isOpaque = false
        root.backgroundColor = NSColor.clear.cgColor

        ground.fillColor = nil
        ground.shadowColor = NSColor.black.cgColor
        ground.shadowOpacity = 0.30
        ground.shadowOffset = .zero
        root.addSublayer(ground)

        // The liquid trick: blur + alpha threshold fuses every part.
        func gooFilters(blur: Double) -> [CIFilter] {
            [CIFilter(name: "CIGaussianBlur",
                      parameters: [kCIInputRadiusKey: blur])!,
             CIFilter(name: "CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 15),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: -5.4)])!,
             CIFilter(name: "CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])!]
        }
        liquid.filters = gooFilters(blur: 3.2)
        root.addSublayer(liquid)
        for strand in strandLayers {
            strand.fillColor = Self.goo
            liquid.addSublayer(strand)
        }
        legsLayer.fillColor = Self.goo
        liquid.addSublayer(legsLayer)
        bodyLayer.fillColor = Self.goo
        liquid.addSublayer(bodyLayer)

        cyanLiquid.filters = gooFilters(blur: 2.6)
        cyanLiquid.shadowColor = Self.cyan
        cyanLiquid.shadowOffset = .zero
        root.addSublayer(cyanLiquid)
        bandLayer.fillColor = nil
        bandLayer.strokeColor = Self.cyan
        bandLayer.lineCap = .round
        cyanLiquid.addSublayer(bandLayer)
        cupL.fillColor = Self.cyan
        cupR.fillColor = Self.cyan
        cyanLiquid.addSublayer(cupL)
        cyanLiquid.addSublayer(cupR)

        // Radial light from upper-left, masked to body+legs.
        shade.type = .radial
        shade.colors = [NSColor(white: 1, alpha: 0.20).cgColor,
                        NSColor(white: 1, alpha: 0.05).cgColor,
                        NSColor(white: 1, alpha: 0).cgColor]
        shade.locations = [0, 0.45, 1]
        shade.startPoint = CGPoint(x: 0.34, y: 0.74)
        shade.endPoint = CGPoint(x: 1.15, y: 1.55)
        shadeBody.fillColor = NSColor.black.cgColor
        shadeLegs.fillColor = NSColor.black.cgColor
        shadeMask.addSublayer(shadeBody)
        shadeMask.addSublayer(shadeLegs)
        shade.mask = shadeMask
        root.addSublayer(shade)

        gloss.fillColor = NSColor(white: 1, alpha: 0.60).cgColor
        for eye in [eyeL, eyeR] { eye.fillColor = NSColor.white.cgColor }
        for pupil in [pupilL, pupilR] { pupil.fillColor = Self.ink }
        for spark in [sparkL, sparkR] { spark.fillColor = NSColor.white.cgColor }
        for lid in [lidL, lidR] { lid.fillColor = Self.goo }
        for blush in [blushL, blushR] {
            blush.fillColor = NSColor(srgbRed: 1, green: 0.55, blue: 0.65,
                                      alpha: 0.45).cgColor
        }
        mouth.fillColor = nil
        mouth.strokeColor = NSColor.white.cgColor
        mouth.lineCap = .round
        sprout.fillColor = NSColor(srgbRed: 0.25, green: 0.80, blue: 0.35,
                                   alpha: 1).cgColor
        badge.fillColor = NSColor.systemOrange.cgColor
        zLayer.string = "z"
        zLayer.font = NSFont.systemFont(ofSize: 13, weight: .bold)
        zLayer.fontSize = 13
        zLayer.contentsScale = 2
        zLayer.foregroundColor = Self.cyan
        zLayer.alignmentMode = .center
        for layer in [gloss, blushL, blushR, eyeL, eyeR, pupilL, pupilR,
                      sparkL, sparkR, lidL, lidR, mouth, sprout, badge] {
            root.addSublayer(layer)
        }
        root.addSublayer(zLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, displayLink == nil {
            let link = displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
            lastTick = CACurrentMediaTime()
            apply(state)  // set the frame-rate tier now, not on next update
        } else if window == nil {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    func apply(_ newState: GooPetState) {
        state = newState
        if newState.isWatching != wasWatching {
            wasWatching = newState.isWatching
            strands.setStuck(newState.isWatching)
            if newState.isWatching { kickSkin(strength: 90) }
        }
        if newState.isPatting && !wasPatting { kickSkin(strength: 70) }
        wasPatting = newState.isPatting
        // Frame-rate tiers: busy 60fps, idle 20fps, sleeping 8fps.
        if let link = displayLink {
            let busy = (newState.behaviour != .idle
                && newState.behaviour != .sleeping
                && newState.behaviour != .perched)
                || newState.isHovered
                || newState.isDropTargeted || !strands.isSettled
            link.preferredFrameRateRange = busy
                ? CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                : newState.isRecording
                ? CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
                : (newState.behaviour == .sleeping
                    ? CAFrameRateRange(minimum: 4, maximum: 12, preferred: 8)
                    : CAFrameRateRange(minimum: 10, maximum: 30, preferred: 20))
        }
    }

    private func kickSkin(strength: Double) {
        guard skin != nil else { return }
        skin!.kick(at: GooSkin.count / 4,
                   velocity: PetPoint(x: 0, y: -strength))
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if window?.isVisible != true { lastTick = now; return }
        let rawDt = max(now - lastTick, 0)
        lastTick = now
        clock += rawDt
        let dt = min(rawDt, 0.05)
        if strands.isSettled, displayLink?.preferredFrameRateRange.preferred == 60,
           state.behaviour == .idle || state.behaviour == .perched {
            apply(state)
        }
        step(dt: dt)
        draw()
    }

    private var isSleeping: Bool { state.behaviour == .sleeping }
    private var isDragged: Bool {
        state.behaviour == .dragged || state.behaviour == .thrown
    }
    private var isCrawling: Bool {
        if case .crawling = state.behaviour { return true }
        return false
    }

    private func step(dt: Double) {
        if skin == nil {
            skin = GooSkin(center: center, radius: radius)
        }
        let breath = 1 + (isSleeping ? 0.035 * sin(clock * 1.1)
                          : 0.018 * sin(clock * 1.6))
        // Recording: the whole body swells a touch with the voice.
        let swell = state.isRecording && !state.isPaused
            ? 1 + 0.05 * min(1, state.level * 1.6) : 1
        let leanTarget = PetPoint(
            x: state.isWhispering ? -0.16
                : min(0.22, max(-0.22, Double(state.gazeOffset.width) * 0.045)),
            y: min(0.12, max(-0.12, -Double(state.gazeOffset.height) * 0.035)))
        let rest = GooSkin.restPoints(
            center: center, radius: radius,
            squashY: state.squash, breath: breath,
            lean: leanTarget, swell: swell)
        skin!.step(dt: dt, rest: rest)
        strands.step(dt: dt)

        // Irregular blink.
        if clock > nextBlink {
            blinkUntil = clock + 0.22
            nextBlink = clock + Double.random(in: 1.8...5.2)
        }
        // Sprout pop spring.
        let sproutTarget = state.hasSprout ? 1.0 : 0.0
        sproutPopV += ((sproutTarget - sproutPop) * 260 - sproutPopV * 15) * dt
        sproutPop += sproutPopV * dt
        // Gaze spring toward cursor / thinking-up / whisper-side.
        let gazeTarget = PetPoint(
            x: state.isWhispering ? -2.4
                : min(3.2, max(-3.2, Double(state.gazeOffset.width) * 0.85)),
            y: state.isThinking ? 2.2
                : min(2.4, max(-2.4, -Double(state.gazeOffset.height) * 0.85)))
        gaze.x += (gazeTarget.x - gaze.x) * min(1, dt * 10)
        gaze.y += (gazeTarget.y - gaze.y) * min(1, dt * 10)
    }

    // MARK: - Drawing

    private func pt(_ p: PetPoint) -> CGPoint { CGPoint(x: p.x, y: p.y) }

    private func ellipse(_ c: PetPoint, _ rx: Double, _ ry: Double) -> CGPath {
        CGPath(ellipseIn: CGRect(x: c.x - rx, y: c.y - ry,
                                 width: rx * 2, height: ry * 2), transform: nil)
    }

    private func skinPath() -> CGPath {
        let pts = skin!.points
        let n = GooSkin.count
        // Two smoothing passes so collision corners round out.
        var smooth = pts
        for _ in 0..<2 {
            let before = smooth
            for i in 0..<n {
                let prev = before[(i + n - 1) % n]
                let next = before[(i + 1) % n]
                smooth[i] = PetPoint(
                    x: prev.x * 0.25 + before[i].x * 0.5 + next.x * 0.25,
                    y: prev.y * 0.25 + before[i].y * 0.5 + next.y * 0.25)
            }
        }
        let path = CGMutablePath()
        path.move(to: pt(smooth[0]))
        for i in 0..<n {
            let p0 = smooth[(i + n - 1) % n], p1 = smooth[i]
            let p2 = smooth[(i + 1) % n], p3 = smooth[(i + 2) % n]
            path.addCurve(
                to: pt(p2),
                control1: pt(PetPoint(x: p1.x + (p2.x - p0.x) / 6,
                                      y: p1.y + (p2.y - p0.y) / 6)),
                control2: pt(PetPoint(x: p2.x - (p3.x - p1.x) / 6,
                                      y: p2.y - (p3.y - p1.y) / 6)))
        }
        path.closeSubpath()
        return path
    }

    /// Tapered limb through points, Catmull-Rom smoothed.
    private func taper(_ points: [PetPoint], _ w0: Double,
                       _ waist: Double, _ w1: Double,
                       into path: CGMutablePath) {
        var fine: [PetPoint] = []
        func at(_ i: Int) -> PetPoint { points[max(0, min(points.count - 1, i))] }
        for i in 0..<(points.count - 1) {
            let a = at(i - 1), b = at(i), c = at(i + 1), e = at(i + 2)
            for step in 0..<6 {
                let t = Double(step) / 6, t2 = t * t, t3 = t2 * t
                func f(_ a: Double, _ b: Double, _ c: Double, _ e: Double) -> Double {
                    0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - e) * t2
                           + (3 * b - a - 3 * c + e) * t3)
                }
                fine.append(PetPoint(x: f(a.x, b.x, c.x, e.x),
                                     y: f(a.y, b.y, c.y, e.y)))
            }
        }
        fine.append(points[points.count - 1])
        var left: [CGPoint] = [], right: [CGPoint] = []
        for (i, p) in fine.enumerated() {
            let q = fine[min(fine.count - 1, i + 1)]
            let o = fine[max(0, i - 1)]
            var dx = q.x - o.x, dy = q.y - o.y
            let len = max(0.001, hypot(dx, dy)); dx /= len; dy /= len
            let s = Double(i) / Double(fine.count - 1)
            let w = s < 0.5 ? w0 + (waist - w0) * pow(s * 2, 0.55)
                : waist + (w1 - waist) * pow((s - 0.5) * 2, 1.8)
            left.append(CGPoint(x: p.x - dy * w, y: p.y + dx * w))
            right.append(CGPoint(x: p.x + dy * w, y: p.y - dx * w))
        }
        path.addLines(between: left + right.reversed())
        path.closeSubpath()
    }

    private func legsPath() -> CGPath {
        let path = CGMutablePath()
        let c = center, r = radius
        let groundY = c.y - r * 1.28
        // Web between the legs so no background chink shows.
        path.addPath(ellipse(PetPoint(x: c.x, y: c.y - r * 0.86),
                             r * 0.52, r * 0.34))
        for k in 0..<4 {
            let f = Double(k) - 1.5
            let side: Double = f > 0 ? 1 : -1
            let hip = PetPoint(x: c.x + f * r * 0.26, y: c.y - r * 0.60)
            let foot: PetPoint
            let knee: PetPoint
            if isDragged {
                // Hanging, wiggling, streaming against the lag.
                let wiggle = sin(clock * 9 + Double(k) * 1.7) * r * 0.13
                foot = PetPoint(x: hip.x + f * r * 0.10 + wiggle
                                    + state.tentacleLagX * 0.35,
                                y: hip.y - r * 0.62)
                knee = PetPoint(x: (hip.x + foot.x) / 2 + f * r * 0.06,
                                y: (hip.y + foot.y) / 2)
            } else if isSleeping {
                foot = PetPoint(x: c.x + f * r * 0.42, y: groundY + r * 0.16)
                knee = PetPoint(x: c.x + f * r * 0.34, y: (hip.y + foot.y) / 2)
            } else {
                let step = isCrawling ? 1.0 : 0.0
                let phase = state.crawlPhase + Double(k) * .pi
                foot = PetPoint(
                    x: c.x + f * r * 0.48 + sin(phase) * 3.4 * step,
                    y: groundY + r * 0.10 + max(0, cos(phase)) * 3.0 * step)
                knee = PetPoint(x: c.x + f * r * 0.34, y: (hip.y + groundY) / 2)
            }
            let curl = PetPoint(x: foot.x + side * r * 0.20, y: foot.y + r * 0.04)
            let tip = PetPoint(x: foot.x + side * r * 0.32, y: foot.y + r * 0.14)
            let limb = CGMutablePath()
            taper([hip, knee, foot, curl, tip],
                  r * 0.22, max(1.7, r * 0.11), max(1.5, r * 0.085), into: limb)
            path.addPath(limb)
        }
        return path
    }

    private func strandPath(_ i: Int) -> CGPath? {
        let reach = strands.reach[i]
        guard reach > 0.02 else { return nil }
        let c = center, r = radius
        // Strands point at the window edge the pet is stuck to:
        // attached to the window's left edge, the pet sits left of
        // it and strands reach right, and so on for each edge.
        let along = Double(i - 1) * r * 0.62
        let root: PetPoint, anchor: PetPoint, sag: PetPoint
        switch state.attachedEdge ?? .left {
        case .left:
            root = PetPoint(x: c.x + r * 0.72, y: c.y + along * 0.55)
            anchor = PetPoint(x: Double(bounds.width) - 2, y: c.y + along)
            sag = PetPoint(x: 0, y: -4)
        case .right:
            root = PetPoint(x: c.x - r * 0.72, y: c.y + along * 0.55)
            anchor = PetPoint(x: 2, y: c.y + along)
            sag = PetPoint(x: 0, y: -4)
        case .top:
            root = PetPoint(x: c.x + along * 0.55, y: c.y - r * 0.72)
            anchor = PetPoint(x: c.x + along, y: 2)
            sag = PetPoint(x: 4, y: 0)
        case .bottom:
            root = PetPoint(x: c.x + along * 0.55, y: c.y + r * 0.72)
            anchor = PetPoint(x: c.x + along, y: Double(bounds.height) - 2)
            sag = PetPoint(x: 4, y: 0)
        }
        let t = min(1, reach)
        let tip = PetPoint(x: root.x + (anchor.x - root.x) * t,
                           y: root.y + (anchor.y - root.y) * t)
        let mid = PetPoint(x: (root.x + tip.x) / 2 + sag.x,
                           y: (root.y + tip.y) / 2 + sag.y)
        let path = CGMutablePath()
        taper([root, mid, tip], r * 0.20, max(1.6, r * 0.085),
              max(1.4, r * 0.07), into: path)
        path.addPath(ellipse(tip, r * 0.13, r * 0.13))  // sticky pad
        return path
    }

    private func draw() {
        guard skin != nil, bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let c = center, r = radius
        let body = skinPath()
        bodyLayer.path = body
        let legs = legsPath()
        legsLayer.path = legs
        for i in 0..<3 { strandLayers[i].path = strandPath(i) }

        // Liquid layers cover only their content (blur cost bound).
        let box = bounds.insetBy(dx: -8, dy: -8)
        for layer in [liquid, cyanLiquid] {
            layer.bounds = box
            layer.position = CGPoint(x: box.midX, y: box.midY)
        }
        shade.frame = bounds
        shadeMask.frame = bounds
        shadeBody.path = body
        shadeLegs.path = legs

        // Ground shadow.
        let groundY = c.y - r * 1.30
        ground.shadowRadius = isDragged ? 7 : 4.5
        ground.shadowPath = CGPath(
            ellipseIn: CGRect(x: c.x - r * 1.05, y: groundY - 2,
                              width: r * 2.1, height: 5), transform: nil)

        // Wet crescent gloss hugging the upper-left skin.
        gloss.path = glossPath()

        drawHeadphone()
        drawFace()
        drawSproutAndBadge()
    }

    private func glossPath() -> CGPath {
        // Arc band just inside the skin, thick in the middle.
        let c = center, r = radius
        let path = CGMutablePath()
        let steps = 10
        var outer: [CGPoint] = [], inner: [CGPoint] = []
        for k in 0...steps {
            let t = Double(k) / Double(steps)
            let angle = (0.58 + t * 0.34) * .pi  // upper-left arc
            let thick = sin(t * .pi) * r * 0.10
            outer.append(CGPoint(x: c.x + cos(angle) * r * 0.86,
                                 y: c.y + sin(angle) * r * 0.86))
            inner.append(CGPoint(x: c.x + cos(angle) * (r * 0.86 - thick),
                                 y: c.y + sin(angle) * (r * 0.86 - thick)))
        }
        path.addLines(between: outer + inner.reversed())
        path.closeSubpath()
        return path
    }

    private func drawHeadphone() {
        let c = center, r = radius
        // Band: thick arc over the dome, fused into the cyan goo.
        let band = CGMutablePath()
        band.addArc(center: pt(PetPoint(x: c.x, y: c.y - (1 - state.squash) * r * 0.5)),
                    radius: r * 1.04 * (0.72 + 0.28 * state.squash),
                    startAngle: .pi * 0.08, endAngle: .pi * 0.92,
                    clockwise: false)
        bandLayer.path = band
        bandLayer.lineWidth = r * 0.20
        // Ear cups: goo blobs on the sides of the head.
        let cupY = c.y + r * 0.10 * state.squash
        cupL.path = ellipse(PetPoint(x: c.x - r * 1.02, y: cupY),
                            r * 0.24, r * 0.34)
        cupR.path = ellipse(PetPoint(x: c.x + r * 1.02, y: cupY),
                            r * 0.24, r * 0.34)
        // Glow = state: recording pulses with the voice, whisper
        // steady-bright, watching soft, idle faint.
        let glow: Double
        if state.isRecording && !state.isPaused {
            glow = 5 + 9 * min(1, state.level * 1.6)
        } else if state.isWhispering {
            glow = 10
        } else if state.isWatching {
            glow = 6
        } else {
            glow = 2.5
        }
        cyanLiquid.shadowRadius = glow
        cyanLiquid.shadowOpacity = (state.isRecording && !state.isPaused)
            || state.isWhispering ? 0.95 : 0.55
    }

    private func drawFace() {
        let c = center, r = radius
        // Face sloshes inside the body under acceleration.
        let slosh = PetPoint(x: Double(state.faceSlosh.width) * 0.55,
                             y: -Double(state.faceSlosh.height) * 0.55)
        let face = PetPoint(x: c.x + slosh.x, y: c.y + r * 0.06 + slosh.y)
        let happy = state.isPatting || state.behaviour == .reacting
        var lid: Double = 1
        if isSleeping { lid = 0.04 }
        else if happy { lid = 0.18 }
        else if clock < blinkUntil {
            lid = abs(cos((blinkUntil - clock) / 0.22 * .pi))
        }
        let eyeRX = r * 0.185, eyeRY = r * 0.235
        for (side, eye, pupil, spark, lidLayer, blush) in [
            (-1.0, eyeL, pupilL, sparkL, lidL, blushL),
            (1.0, eyeR, pupilR, sparkR, lidR, blushR)] {
            let eyeC = PetPoint(x: face.x + side * r * 0.34, y: face.y + r * 0.14)
            eye.path = ellipse(eyeC, eyeRX, eyeRY)
            let pupilC = PetPoint(x: eyeC.x + gaze.x, y: eyeC.y + gaze.y)
            pupil.path = ellipse(pupilC, eyeRX * 0.52, eyeRY * 0.55)
            spark.path = ellipse(
                PetPoint(x: pupilC.x - eyeRX * 0.20, y: pupilC.y + eyeRY * 0.24),
                eyeRX * 0.20, eyeRY * 0.20)
            // Lid: goo ellipse sliding down over the eye.
            let lidDrop = (1 - lid) * eyeRY * 1.9
            lidLayer.path = lid > 0.97 ? nil : ellipse(
                PetPoint(x: eyeC.x, y: eyeC.y + eyeRY * 1.05 - lidDrop),
                eyeRX * 1.15, eyeRY * 1.05)
            blush.path = ellipse(
                PetPoint(x: face.x + side * r * 0.58, y: face.y - r * 0.16),
                r * 0.15, r * 0.085)
        }
        // Mouth: smile / open O (drop, dragged) / flat (thinking).
        let mouthC = PetPoint(x: face.x, y: face.y - r * 0.30)
        let path = CGMutablePath()
        if state.isDropTargeted || isDragged {
            mouth.fillColor = NSColor.white.cgColor
            mouth.strokeColor = nil
            path.addPath(ellipse(mouthC, r * 0.11, r * 0.14))
        } else {
            mouth.fillColor = nil
            mouth.strokeColor = NSColor.white.cgColor
            mouth.lineWidth = 2.1
            let depth = happy ? r * 0.20 : (state.isThinking ? r * 0.03 : r * 0.13)
            path.move(to: CGPoint(x: mouthC.x - r * 0.20, y: mouthC.y + depth * 0.4))
            path.addQuadCurve(
                to: CGPoint(x: mouthC.x + r * 0.20, y: mouthC.y + depth * 0.4),
                control: CGPoint(x: mouthC.x, y: mouthC.y - depth))
        }
        mouth.path = path
    }

    private func drawSproutAndBadge() {
        let c = center, r = radius
        if sproutPop > 0.03 && !isSleeping {
            let base = PetPoint(x: c.x, y: c.y + r * 1.02)
            let h = r * 0.42 * sproutPop
            let path = CGMutablePath()
            path.move(to: pt(base))
            path.addQuadCurve(
                to: CGPoint(x: base.x, y: base.y + h),
                control: CGPoint(x: base.x + 2, y: base.y + h * 0.6))
            // Two leaves.
            for side in [-1.0, 1.0] {
                let tip = PetPoint(x: base.x + side * r * 0.30 * sproutPop,
                                   y: base.y + h + r * 0.10 * sproutPop)
                path.move(to: CGPoint(x: base.x, y: base.y + h * 0.92))
                path.addQuadCurve(
                    to: pt(tip),
                    control: CGPoint(x: base.x + side * r * 0.10,
                                     y: base.y + h + r * 0.16 * sproutPop))
                path.addQuadCurve(
                    to: CGPoint(x: base.x, y: base.y + h * 0.92),
                    control: CGPoint(x: base.x + side * r * 0.22 * sproutPop,
                                     y: base.y + h * 0.72))
            }
            sprout.path = path.copy(strokingWithWidth: 2.6, lineCap: .round,
                                    lineJoin: .round, miterLimit: 1)
        } else {
            sprout.path = nil
        }
        badge.path = state.hasUpdate
            ? ellipse(PetPoint(x: c.x + r * 0.95, y: c.y + r * 0.95), 4.5, 4.5)
            : nil
        if isSleeping {
            let phase = (clock * 0.4).truncatingRemainder(dividingBy: 1)
            zLayer.opacity = Float(0.9 * (1 - phase))
            zLayer.frame = CGRect(x: c.x + r * 0.55 + phase * 10,
                                  y: c.y + r * 0.75 + phase * 20,
                                  width: 18, height: 18)
        } else {
            zLayer.opacity = 0
        }
    }
}
