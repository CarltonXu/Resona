import AppKit
import CoreImage
import QuartzCore

/// Monitoring border around the attached window, Tako
/// Enchant-style (MIT, see NOTICE): an ink/brand base edge on
/// all four sides plus one bright runner segment travelling
/// the edge via strokeStart/strokeEnd, saying "this window is
/// being watched". Period and tail length distinguish plain
/// watching from active OCR/recording (AttachBorderPolicy);
/// paused or un-authorized watching renders a muted static
/// dashed frame, and Reduce Motion parks the runner — the
/// indicator never claims to be looking when it is not.
///
/// The panel is click-through (`ignoresMouseEvents`), never
/// becomes key, and sits below the pet panel. Colours follow
/// the system appearance (light/dark, including follow-system
/// switches while attached).
final class AttachBorderView: NSView {
    private let baseStroke = CAShapeLayer()
    private let runner = CAShapeLayer()
    // Tako Enchant ceremony: uneven ink band revealed by a
    // wipe spreading from the grip, jelly snapshot rippling.
    private let inkBand = CAShapeLayer()
    private let wipe = CAShapeLayer()
    private let jelly = CALayer()
    private var jellyTimer: Timer?
    private var jellyStart: CFTimeInterval = 0
    private var gripFraction: Double = 0.5
    private var ceremonySeed: UInt64 = 42
    private var mode: AttachBorderMode = .watching
    private var animating = false
    private var animatedTail: Double = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor

        jelly.isHidden = true
        jelly.contentsGravity = .resize
        layer?.addSublayer(jelly)
        inkBand.fillColor = NSColor(srgbRed: 0.30, green: 0.26,
                                    blue: 0.88, alpha: 0.9).cgColor
        wipe.fillColor = nil
        wipe.strokeColor = NSColor.black.cgColor
        wipe.lineWidth = 48
        wipe.lineCap = .butt
        inkBand.mask = wipe
        layer?.addSublayer(inkBand)
        baseStroke.fillColor = nil
        baseStroke.lineWidth = 1.5
        layer?.addSublayer(baseStroke)

        runner.fillColor = nil
        runner.lineWidth = 2.6
        runner.lineCap = .round
        runner.shadowOffset = .zero
        layer?.addSublayer(runner)
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unused") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private func applyAppearance() {
        if mode == .paused {
            let muted = (isDark ? NSColor.white : NSColor.black)
                .withAlphaComponent(0.35)
            baseStroke.strokeColor = muted.cgColor
            baseStroke.lineDashPattern = [7, 6]
            runner.isHidden = true
            return
        }
        // Ink edge in the brand indigo, bright cyan runner —
        // legible on light and dark windows alike.
        let indigo = NSColor(srgbRed: 0.30, green: 0.26,
                             blue: 0.88, alpha: 1)
        let cyan = NSColor(srgbRed: 0.30, green: 0.92,
                           blue: 1.0, alpha: 1)
        baseStroke.lineDashPattern = nil
        baseStroke.strokeColor = indigo
            .withAlphaComponent(isDark ? 0.65 : 0.50).cgColor
        runner.isHidden = false
        runner.strokeColor = cyan
            .withAlphaComponent(isDark ? 1.0 : 0.92).cgColor
        runner.shadowColor = cyan.cgColor
        runner.shadowRadius = 4
        runner.shadowOpacity = isDark ? 0.8 : 0.45
    }

    func setMode(_ newMode: AttachBorderMode) {
        guard newMode != mode else { return }
        mode = newMode
        applyAppearance()
        updateAnimation(force: true)
    }

    override func layout() {
        super.layout()
        // Degenerate bounds (panel mid-resize / tiny window):
        // a negative-size rounded rect is undefined for
        // CGPath — clear instead of constructing one.
        guard bounds.width > 8, bounds.height > 8 else {
            baseStroke.path = nil
            runner.path = nil
            inkBand.path = nil
            wipe.path = nil
            return
        }
        let rect = bounds.insetBy(dx: 16, dy: 16)
        let path = CGPath(roundedRect: rect, cornerWidth: 11,
                          cornerHeight: 11, transform: nil)
        // No implicit layer animation: layout runs in the
        // display pass, outside the controller's
        // CATransaction, so a bare frame assignment eased the
        // runner/base layers toward the new bounds over
        // ~0.25 s — the border visibly trailing the window
        // through every resize/switch animation even though
        // the panel itself had already landed (Tako's
        // Enchant.sync disables actions the same way).
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        baseStroke.frame = bounds
        baseStroke.path = path
        runner.frame = bounds
        runner.path = path
        inkBand.frame = bounds
        inkBand.path = Self.inkedBand(rect: rect, seed: ceremonySeed,
                                      grip: gripFraction)
        wipe.frame = bounds
        wipe.path = path
        jelly.frame = rect
        CATransaction.commit()
        updateAnimation()
    }

    /// The runner: strokeStart and strokeEnd chase each other
    /// around the closed edge with a constant `tail` gap,
    /// linear and repeating (Tako's Enchant runner). Parked
    /// (Reduce Motion) the segment rests at the start of the
    /// edge; paused hides it entirely.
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
        guard mode != .paused else { return }
        if !shouldAnimate {
            // Parked segment: still says "attached", no motion.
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
        // Model values match the animation's end state so a
        // removed animation never flashes the full edge.
        runner.strokeStart = 1 - tail
        runner.strokeEnd = 1
    }

    /// Uneven brush-ink band: width swells near the grip,
    /// drips hang off the bottom (Tako inkedBand).
    static func inkedBand(rect: CGRect, seed: UInt64,
                          grip: Double) -> CGPath {
        var state = seed &* 2_654_435_761 &+ 1
        func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return Double(state >> 40) / Double(1 << 24)
        }
        let phase1 = next() * 6.28, phase2 = next() * 6.28
        let perimeter = 2 * (rect.width + rect.height)
        let count = max(120, Int(perimeter / 7))
        var outer: [CGPoint] = [], inner: [CGPoint] = []
        for i in 0..<count {
            let t = Double(i) / Double(count)
            // Point on rounded rect perimeter (approx).
            let d = t * perimeter
            let p: CGPoint, n: CGPoint
            if d < rect.width {
                p = CGPoint(x: rect.minX + d, y: rect.maxY); n = CGPoint(x: 0, y: 1)
            } else if d < rect.width + rect.height {
                p = CGPoint(x: rect.maxX, y: rect.maxY - (d - rect.width)); n = CGPoint(x: 1, y: 0)
            } else if d < 2 * rect.width + rect.height {
                p = CGPoint(x: rect.maxX - (d - rect.width - rect.height), y: rect.minY); n = CGPoint(x: 0, y: -1)
            } else {
                p = CGPoint(x: rect.minX, y: rect.minY + (d - 2 * rect.width - rect.height)); n = CGPoint(x: -1, y: 0)
            }
            var width = 1.15 + 0.5 * sin(t * 37 + phase1)
                * sin(t * 11 + phase2) + 0.3 * sin(t * 89 + phase2)
            let dt = min(abs(t - grip), 1 - abs(t - grip)) * perimeter
            width += 4.5 * exp(-(dt * dt) / (70 * 70))
            if n.y < -0.5 {
                width += 3.0 * pow(max(0, sin(t * 140 + phase1)), 8)
            }
            width = max(0.55, width)
            outer.append(CGPoint(x: p.x + n.x * width,
                                 y: p.y + n.y * width))
            inner.append(p)
        }
        let path = CGMutablePath()
        path.addLines(between: outer); path.closeSubpath()
        path.addLines(between: inner.reversed()); path.closeSubpath()
        return path
    }

    /// Attach ceremony: ink spreads both ways from the grip
    /// over 0.75 s; jelly snapshot ripples from the grip.
    func startCeremony(grip: Double, image: CGImage?) {
        gripFraction = grip
        ceremonySeed = UInt64.random(in: 1...99_999)
        needsLayout = true
        layoutSubtreeIfNeeded()
        wipe.removeAllAnimations()
        for (key, from, to) in [("strokeStart", grip, 0.0),
                                ("strokeEnd", grip, 1.0)]
            as [(String, Double, Double)] {
            let grow = CABasicAnimation(keyPath: key)
            grow.fromValue = from; grow.toValue = to
            grow.duration = PetAttachCeremony.spreadDuration
            grow.timingFunction = CAMediaTimingFunction(
                controlPoints: 0.2, 0.75, 0.25, 1)
            wipe.add(grow, forKey: key)
        }
        wipe.strokeStart = 0; wipe.strokeEnd = 1
        guard let image else { return }
        jelly.contents = image
        jelly.contentsScale = window?.backingScaleFactor ?? 2
        jelly.isHidden = false
        jellyStart = CACurrentMediaTime()
        jellyTimer?.invalidate()
        jellyTimer = Timer.scheduledTimer(
            withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            self?.stepJelly()
        }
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
            let scale = jelly.contentsScale
            let centre = CGPoint(
                x: jelly.bounds.width * gripFraction * scale,
                y: jelly.bounds.height * 0.5 * scale)
            let filter = CIFilter(name: "CIBumpDistortion",
                parameters: [
                    kCIInputCenterKey: CIVector(x: centre.x, y: centre.y),
                    kCIInputRadiusKey: PetAttachCeremony.jellyRadius(
                        elapsed: t,
                        windowLongSide: max(jelly.bounds.width,
                                            jelly.bounds.height)) * scale,
                    kCIInputScaleKey: PetAttachCeremony.jellyScale(
                        elapsed: t)])
            jelly.filters = filter.map { [$0] }
        }
        CATransaction.commit()
    }

    /// Peel: ink runs back to the grip and snaps (0.32 s).
    func peel() {
        for (key, from, to) in [("strokeStart", 0.0, gripFraction),
                                ("strokeEnd", 1.0, gripFraction)]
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

    /// Re-evaluate the runner after the panel orders front
    /// (layout may have run while it was still hidden).
    func refreshAnimation() { updateAnimation(force: true) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAnimation(force: true)
    }
}
