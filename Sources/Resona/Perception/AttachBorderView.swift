import AppKit
import CoreImage
import QuartzCore

/// The ink around the attached window — Tako Enchant copied
/// as-is (MIT, see NOTICE), Carlton 2026-12-24: no Resona
/// marquee/glow/dashed frame of our own. An uneven ink band
/// (thick at the grip, drips off the bottom) spreads both
/// ways from the grip over 0.75 s; the window's real picture
/// jellies once, rippling out from the grip over 0.85 s
/// (CIBumpDistortion, -0.24·exp(-5.2t)·cos(17t), radius
/// growing from 0.42·longSide); while it reads/works one ink
/// runner segment travels the four edges (reading 5 s tail
/// 0.09 width 2.2, working 2.2 s tail 0.16 width 2.8);
/// paused/un-authorized is Tako's idle — band only, runner
/// hidden. Peel runs the ink back to the grip in 0.32 s.
///
/// Ink is Tako's near-black, flipping to near-white on a
/// dark window (sampled from the ceremony picture's grip
/// strip, system appearance until then). Without Screen
/// Recording there is no picture to jelly — ink spread and
/// runner still run, and the menu/notice say it cannot see
/// (degrade visibly, never silently).
///
/// The panel is click-through, never key, stacked above the
/// target and below the pet, transient for Mission Control.
final class AttachBorderView: NSView {
    private let inkBand = CAShapeLayer()
    private let wipe = CAShapeLayer()
    private let runner = CAShapeLayer()
    private let jelly = CALayer()
    private var windowRectInBounds: CGRect?
    private var inwardEdges: AttachFlushEdges = []
    private var jellyTimer: Timer?
    private var jellyStart: CFTimeInterval = 0
    private var jellyImageSize = CGSize.zero
    /// Grip on the window edge, normalized AppKit axes.
    private var grip = CGPoint(x: 1, y: 0.5)
    private var ceremonySeed: UInt64 = 42
    private var mode: AttachBorderMode = .watching
    private var animating = false
    private var animatedTail: Double = 0
    /// Dark window under the ink (Tako goo.onDark).
    private var onDark: Bool?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        layerUsesCoreImageFilters = true

        jelly.isHidden = true
        jelly.contentsGravity = .resize
        layer?.addSublayer(jelly)

        inkBand.mask = wipe
        wipe.fillColor = nil
        wipe.strokeColor = NSColor.black.cgColor
        wipe.lineWidth = 48
        wipe.lineCap = .butt
        layer?.addSublayer(inkBand)

        runner.fillColor = nil
        runner.lineCap = .round
        runner.opacity = 0
        layer?.addSublayer(runner)
        applyInk()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unused") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyInk()
    }

    /// Tako ink: near-black, near-white on a dark window.
    private var ink: NSColor {
        let dark = onDark
            ?? (effectiveAppearance.bestMatch(
                from: [.aqua, .darkAqua]) == .darkAqua)
        return dark
            ? NSColor(white: 0.93, alpha: 1)
            : NSColor(srgbRed: 0.055, green: 0.055,
                      blue: 0.06, alpha: 1)
    }

    private func applyInk() {
        inkBand.fillColor = ink.cgColor
        runner.strokeColor = ink.cgColor
    }

    private func applyBackingScale() {
        let scale = window?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor
            ?? 2.0
        layer?.contentsScale = scale
        inkBand.contentsScale = scale
        wipe.contentsScale = scale
        runner.contentsScale = scale
    }

    func configureGeometry(windowRect: CGRect,
                           inwardEdges: AttachFlushEdges) {
        let changed = windowRectInBounds != windowRect
            || self.inwardEdges != inwardEdges
        windowRectInBounds = windowRect
        self.inwardEdges = inwardEdges
        if changed {
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
    }

    func setMode(_ newMode: AttachBorderMode) {
        guard newMode != mode else { return }
        mode = newMode
        updateAnimation(force: true)
    }

    override func layout() {
        super.layout()
        guard bounds.width > 8, bounds.height > 8 else {
            runner.path = nil
            inkBand.path = nil
            wipe.path = nil
            return
        }
        let rect = windowRectInBounds ?? bounds.insetBy(dx: 16, dy: 16)
        guard rect.width > 16, rect.height > 16 else {
            runner.path = nil
            inkBand.path = nil
            wipe.path = nil
            return
        }
        let gripPoint = CGPoint(
            x: rect.minX + grip.x * rect.width,
            y: rect.minY + grip.y * rect.height)
        // Edge path starts at the grip's antipode (halfway
        // round the perimeter) so the wipe spread/peel run
        // both ways from the grip at fraction 0.5, exactly
        // Tako's startFraction construction generalized to
        // all four edges. Flush screen edges tuck runner
        // inward slightly so it never clips off-screen or
        // behind the menu bar.
        let wipePath = Self.edgePath(rect: rect, grip: gripPoint)
        let runnerRect = Self.insetRect(rect, inward: inwardEdges, amount: 1.5)
        let runnerGrip = CGPoint(
            x: runnerRect.minX + grip.x * runnerRect.width,
            y: runnerRect.minY + grip.y * runnerRect.height)
        let runnerPath = Self.edgePath(rect: runnerRect, grip: runnerGrip)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyBackingScale()
        runner.frame = bounds
        runner.path = runnerPath
        inkBand.frame = bounds
        inkBand.path = Self.inkedBand(rect: rect,
                                      seed: ceremonySeed,
                                      grip: gripPoint,
                                      inward: inwardEdges)
        wipe.frame = bounds
        wipe.path = wipePath
        jelly.frame = rect
        CATransaction.commit()
        updateAnimation()
    }

    static func insetRect(_ rect: CGRect,
                          inward: AttachFlushEdges,
                          amount: CGFloat) -> CGRect {
        let left = inward.contains(.left) ? amount : 0
        let right = inward.contains(.right) ? amount : 0
        let bottom = inward.contains(.bottom) ? amount : 0
        let top = inward.contains(.top) ? amount : 0
        return CGRect(
            x: rect.minX + left,
            y: rect.minY + bottom,
            width: max(16, rect.width - left - right),
            height: max(16, rect.height - bottom - top))
    }

    /// Rounded-rect perimeter (radius 11, Tako) as one open
    /// line starting at the grip's antipode, walking
    /// clockwise (y-up), so the grip sits at fraction 0.5.
    static func edgePath(rect: CGRect, grip: CGPoint) -> CGPath {
        let r: CGFloat = 11
        let perimeter = Self.perimeter(rect: rect, radius: r)
        let gripD = Self.distanceAlong(rect: rect, radius: r,
                                       point: grip)
        let startD = gripD + perimeter / 2
        let path = CGMutablePath()
        let steps = max(160, Int(perimeter / 6))
        for i in 0...steps {
            let d = startD + perimeter * CGFloat(i) / CGFloat(steps)
            let (p, _) = Self.pointOnRoundedRect(
                rect: rect, radius: r, distance: d)
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        return path
    }

    static func perimeter(rect: CGRect, radius r: CGFloat) -> CGFloat {
        2 * (rect.width - 2 * r) + 2 * (rect.height - 2 * r)
            + 2 * .pi * r
    }

    /// Distance clockwise from the top edge's left end
    /// (y-up) to the perimeter point nearest `point`.
    static func distanceAlong(rect: CGRect, radius r: CGFloat,
                              point: CGPoint) -> CGFloat {
        // Project onto the four straight runs / corners by
        // sampling the same walk pointOnRoundedRect uses.
        let perimeter = Self.perimeter(rect: rect, radius: r)
        var best: CGFloat = 0, bestDist = CGFloat.greatestFiniteMagnitude
        let steps = 720
        for i in 0..<steps {
            let d = perimeter * CGFloat(i) / CGFloat(steps)
            let (p, _) = Self.pointOnRoundedRect(
                rect: rect, radius: r, distance: d)
            let dist = hypot(p.x - point.x, p.y - point.y)
            if dist < bestDist { bestDist = dist; best = d }
        }
        return best
    }

    /// Tako pointOnRoundedRect: clockwise from top-left,
    /// returns point + outward normal. Distance wraps.
    static func pointOnRoundedRect(rect: CGRect, radius r: CGFloat,
                                   distance given: CGFloat)
        -> (CGPoint, CGPoint) {
        let w = rect.width - 2 * r, h = rect.height - 2 * r
        let arc = CGFloat.pi / 2 * r
        let total = 2 * w + 2 * h + 4 * arc
        var d = given.truncatingRemainder(dividingBy: total)
        if d < 0 { d += total }
        if d < w {
            return (CGPoint(x: rect.minX + r + d, y: rect.maxY),
                    CGPoint(x: 0, y: 1))
        }
        d -= w
        func corner(_ cx: CGFloat, _ cy: CGFloat,
                    _ from: CGFloat) -> (CGPoint, CGPoint) {
            let a = from - d / r
            return (CGPoint(x: cx + cos(a) * r, y: cy + sin(a) * r),
                    CGPoint(x: cos(a), y: sin(a)))
        }
        if d < arc { return corner(rect.maxX - r, rect.maxY - r, .pi / 2) }
        d -= arc
        if d < h {
            return (CGPoint(x: rect.maxX, y: rect.maxY - r - d),
                    CGPoint(x: 1, y: 0))
        }
        d -= h
        if d < arc { return corner(rect.maxX - r, rect.minY + r, 0) }
        d -= arc
        if d < w {
            return (CGPoint(x: rect.maxX - r - d, y: rect.minY),
                    CGPoint(x: 0, y: -1))
        }
        d -= w
        if d < arc { return corner(rect.minX + r, rect.minY + r, -.pi / 2) }
        d -= arc
        if d < h {
            return (CGPoint(x: rect.minX, y: rect.minY + r + d),
                    CGPoint(x: -1, y: 0))
        }
        d -= h
        return corner(rect.minX + r, rect.maxY - r, .pi)
    }

    /// Tako inkedBand: uneven brush width, swelling by the
    /// grip, drips hanging off the bottom, seeded so one
    /// window keeps its marks while resized. Flush edges tuck
    /// ink inward so borders never disappear off-screen or
    /// bleed across multi-monitor seams.
    static func inkedBand(rect: CGRect, seed: UInt64,
                          grip: CGPoint,
                          inward: AttachFlushEdges = []) -> CGPath {
        var state = seed &* 2_654_435_761 &+ 1
        func next() -> Double {
            state = state &* 6_364_136_223_846_793_005
                &+ 1_442_695_040_888_963_407
            return Double(state >> 40) / Double(1 << 24)
        }
        let r: CGFloat = 11
        let perimeter = Self.perimeter(rect: rect, radius: r)
        let count = max(120, Int(perimeter / 7))
        let phase1 = next() * 6.28, phase2 = next() * 6.28
        var drips: [(x: CGFloat, width: CGFloat, length: CGFloat)] = []
        for _ in 0..<max(3, Int(rect.width / 260)) {
            drips.append((
                rect.minX + r + CGFloat(next()) * (rect.width - 2 * r),
                7 + CGFloat(next()) * 7,
                3 + CGFloat(next()) * 9))
        }
        var outer: [CGPoint] = [], inner: [CGPoint] = []
        for i in 0..<count {
            let t = Double(i) / Double(count)
            let (p, n) = Self.pointOnRoundedRect(
                rect: rect, radius: r,
                distance: perimeter * CGFloat(t))
            var width = CGFloat(2.4 + 0.7 * sin(t * 37 + phase1)
                * sin(t * 11 + phase2) + 0.3 * sin(t * 89 + phase2))
            let toGrip = hypot(p.x - grip.x, p.y - grip.y)
            width += 4.5 * exp(-(toGrip * toGrip) / (70 * 70))
            if n.y < -0.5 {
                for drip in drips {
                    let dx = (p.x - drip.x) / drip.width
                    width += drip.length * exp(-dx * dx * 2.2)
                }
            }
            width = max(1.4, width)
            let effNx = (n.x < -0.2 && inward.contains(.left))
                || (n.x > 0.2 && inward.contains(.right))
                ? -n.x : n.x
            let effNy = (n.y < -0.2 && inward.contains(.bottom))
                || (n.y > 0.2 && inward.contains(.top))
                ? -n.y : n.y
            outer.append(CGPoint(x: p.x + effNx * width,
                                 y: p.y + effNy * width))
            inner.append(p)
        }
        let path = CGMutablePath()
        path.addLines(between: outer); path.closeSubpath()
        path.addLines(between: inner.reversed()); path.closeSubpath()
        return path
    }

    /// The runner (Tako setMood): reading/watching ambles,
    /// working/active hurries with a longer tail, idle/paused
    /// fades out. Reduce Motion parks the segment.
    private func updateAnimation(force: Bool = false) {
        let reduceMotion = NSWorkspace.shared
            .accessibilityDisplayShouldReduceMotion
        let params = AttachBorderPolicy.runner(
            mode: mode, reduceMotion: reduceMotion)
        let shouldAnimate = params.animated
            && window?.isVisible == true && bounds.width > 0
        guard force || shouldAnimate != animating
                || (shouldAnimate && params.tail != animatedTail)
        else { return }
        animating = shouldAnimate
        animatedTail = params.tail
        runner.removeAnimation(forKey: "runner-start")
        runner.removeAnimation(forKey: "runner-end")
        runner.removeAnimation(forKey: "fade")
        runner.opacity = mode == .paused ? 0.55 : 1
        runner.lineWidth = mode == .active ? 2.8
            : mode == .paused ? 2.0 : 2.2
        applyInk()
        if !shouldAnimate {
            let window = AttachBorderPolicy.strokeWindow(
                t: params.tail, tail: params.tail)
            runner.strokeStart = CGFloat(window.start)
            runner.strokeEnd = CGFloat(window.end)
            return
        }
        let tail = CGFloat(params.tail)
        for (key, name, offset) in
            [("strokeEnd", "runner-end", tail),
             ("strokeStart", "runner-start", 0)] as
            [(String, String, CGFloat)] {
            let run = CABasicAnimation(keyPath: key)
            run.fromValue = offset - tail
            run.toValue = 1 + offset
            run.duration = params.period
            run.repeatCount = .infinity
            run.timingFunction = CAMediaTimingFunction(name: .linear)
            runner.add(run, forKey: name)
        }
        runner.strokeStart = 1 - tail
        runner.strokeEnd = 1
    }

    func prepareCeremony(grip: CGPoint) {
        self.grip = grip
        self.ceremonySeed = UInt64.random(in: 1...99_999)
        self.onDark = nil
        applyInk()
        needsLayout = true
    }

    /// Attach ceremony (Tako attach+shudder): ink spreads
    /// both ways from the grip over 0.75 s; the window's
    /// real picture ripples out from the grip. No picture
    /// (un-authorized) = ink only, visibly degraded.
    func startCeremony(grip: CGPoint, image: CGImage?,
                       keepSeed: Bool = false) {
        self.grip = grip
        if !keepSeed {
            ceremonySeed = UInt64.random(in: 1...99_999)
        }
        if let image, let dark = Self.sampleDark(image: image,
                                                  grip: grip) {
            onDark = dark
            applyInk()
        }
        // Ink spread starts at the attach instant; the jelly
        // picture is captured async and joins via startJelly
        // (waiting for capture first made the whole ceremony
        // late/invisible — Carlton 2026-12-24).
        needsLayout = true
        layoutSubtreeIfNeeded()
        wipe.removeAllAnimations()
        for (key, from, to) in [("strokeStart", 0.5, 0.0),
                                ("strokeEnd", 0.5, 1.0)]
            as [(String, Double, Double)] {
            let grow = CABasicAnimation(keyPath: key)
            grow.fromValue = from; grow.toValue = to
            grow.duration = PetAttachCeremony.spreadDuration
            grow.timingFunction = CAMediaTimingFunction(
                controlPoints: 0.2, 0.75, 0.25, 1)
            wipe.add(grow, forKey: key)
        }
        wipe.strokeStart = 0; wipe.strokeEnd = 1
        updateAnimation(force: true)
        if let image { startJelly(image: image) }
    }

    /// The window picture ripples from the grip. Centre and
    /// radius are in the picture's own pixels (CIBumpDistortion
    /// image space) — feeding view points x backing scale put
    /// the centre outside the captured image and flattened
    /// the ripple to nothing.
    func startJelly(image: CGImage) {
        if let dark = Self.sampleDark(image: image, grip: grip) {
            onDark = dark
            applyInk()
        }
        jellyImageSize = CGSize(width: image.width,
                                height: image.height)
        jelly.contents = image
        if jelly.bounds.width > 0 {
            jelly.contentsScale = CGFloat(image.width)
                / jelly.bounds.width
        }
        jelly.isHidden = false
        jellyStart = CACurrentMediaTime()
        jellyTimer?.invalidate()
        jellyTimer = Timer.scheduledTimer(
            withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            self?.stepJelly()
        }
        stepJelly()
    }

    /// Mean luminance of the strip inside the grip edge —
    /// Tako reads dark/light off where the body sits.
    static func sampleDark(image: CGImage, grip: CGPoint) -> Bool? {
        let w = image.width, h = image.height
        guard w > 8, h > 8 else { return nil }
        // Image rows are top-down; grip.y is AppKit (up).
        let cx = min(max(Int(grip.x * CGFloat(w)), 4), w - 5)
        let cy = min(max(Int((1 - grip.y) * CGFloat(h)), 4), h - 5)
        let box = CGRect(x: cx - 4, y: cy - 4, width: 8, height: 8)
        guard let crop = image.cropping(to: box) else { return nil }
        var pixels = [UInt8](repeating: 0, count: 8 * 8 * 4)
        guard let ctx = CGContext(
            data: &pixels, width: 8, height: 8,
            bitsPerComponent: 8, bytesPerRow: 32,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        var sum = 0.0
        for i in 0..<(8 * 8) {
            sum += 0.2126 * Double(pixels[i * 4])
                + 0.7152 * Double(pixels[i * 4 + 1])
                + 0.0722 * Double(pixels[i * 4 + 2])
        }
        return sum / Double(8 * 8 * 255) < 0.45
    }

    private func stepJelly() {
        let t = CACurrentMediaTime() - jellyStart
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if t >= PetAttachCeremony.jellyDuration {
            jellyTimer?.invalidate(); jellyTimer = nil
            jelly.filters = nil; jelly.isHidden = true
            jelly.contents = nil
        } else {
            // Ripple centre = the grip itself, in picture
            // pixels (CI origin bottom-left, grip y-up).
            let centre = CGPoint(
                x: jellyImageSize.width * grip.x,
                y: jellyImageSize.height * grip.y)
            let filter = CIFilter(name: "CIBumpDistortion",
                parameters: [
                    kCIInputCenterKey: CIVector(x: centre.x, y: centre.y),
                    kCIInputRadiusKey: PetAttachCeremony.jellyRadius(
                        elapsed: t,
                        windowLongSide: max(jellyImageSize.width,
                                            jellyImageSize.height)),
                    kCIInputScaleKey: PetAttachCeremony.jellyScale(
                        elapsed: t)])
            jelly.filters = filter.map { [$0] }
        }
        CATransaction.commit()
    }

    /// Peel: ink runs back to the grip and snaps (0.32 s).
    func peel() {
        for (key, from, to) in [("strokeStart", 0.0, 0.5),
                                ("strokeEnd", 1.0, 0.5)]
            as [(String, Double, Double)] {
            let back = CABasicAnimation(keyPath: key)
            back.fromValue = from; back.toValue = to
            back.duration = PetAttachCeremony.peelDuration
            back.timingFunction = CAMediaTimingFunction(name: .easeIn)
            back.fillMode = .forwards
            back.isRemovedOnCompletion = false
            wipe.add(back, forKey: key)
        }
    }

    func refreshAnimation() { updateAnimation(force: true) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyBackingScale()
        updateAnimation(force: true)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyBackingScale()
        needsLayout = true
    }
}
