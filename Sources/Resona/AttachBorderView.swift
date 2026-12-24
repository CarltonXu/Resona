import AppKit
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
    private var mode: AttachBorderMode = .watching
    private var animating = false
    private var animatedTail: Double = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor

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
            return
        }
        let rect = bounds.insetBy(dx: 2, dy: 2)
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

    /// Re-evaluate the runner after the panel orders front
    /// (layout may have run while it was still hidden).
    func refreshAnimation() { updateAnimation(force: true) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAnimation(force: true)
    }
}
