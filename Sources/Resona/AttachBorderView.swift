import AppKit
import QuartzCore

/// Monitoring border around the attached window: a flowing
/// light frame on all four edges saying "this window is being
/// assisted/watched" (the Tako-style indicator Carlton asked
/// for; form adapted under Tako's MIT licence — see NOTICE).
///
/// The panel is click-through (`ignoresMouseEvents`), never
/// becomes key, and sits below the pet panel. Colours follow
/// the system appearance (light/dark, including follow-system
/// switches while attached). Paused watching renders a muted
/// static dashed frame instead of the flowing one, so the
/// indicator never claims to be looking when it is not.
/// Reduce Motion gets a static frame too.
final class AttachBorderView: NSView {
    enum Mode: Equatable {
        case watching   // flowing light
        case paused     // muted static dashes
    }

    private let gradient = CAGradientLayer()
    private let maskShape = CAShapeLayer()
    private let baseStroke = CAShapeLayer()
    private var mode: Mode = .watching
    private var animating = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor

        baseStroke.fillColor = nil
        baseStroke.lineWidth = 1.5
        layer?.addSublayer(baseStroke)

        gradient.type = .conic
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        maskShape.fillColor = nil
        maskShape.lineWidth = 2.5
        maskShape.lineDashPattern = [46, 30]
        maskShape.lineCap = .round
        gradient.mask = maskShape
        layer?.addSublayer(gradient)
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
        let cyan = NSColor(srgbRed: 0.30, green: 0.92, blue: 1.0, alpha: 1)
        let indigo = NSColor(srgbRed: 0.36, green: 0.32, blue: 0.95, alpha: 1)
        let violet = NSColor(srgbRed: 0.62, green: 0.36, blue: 0.98, alpha: 1)
        if mode == .paused {
            let muted = (isDark ? NSColor.white : NSColor.black)
                .withAlphaComponent(0.35)
            baseStroke.strokeColor = muted.cgColor
            baseStroke.lineDashPattern = [7, 6]
            gradient.isHidden = true
            return
        }
        baseStroke.lineDashPattern = nil
        baseStroke.strokeColor = indigo
            .withAlphaComponent(isDark ? 0.55 : 0.40).cgColor
        gradient.isHidden = false
        let bright = isDark ? 1.0 : 0.92
        gradient.colors = [
            cyan.withAlphaComponent(bright).cgColor,
            indigo.withAlphaComponent(bright).cgColor,
            violet.withAlphaComponent(bright).cgColor,
            cyan.withAlphaComponent(0.15).cgColor,
            cyan.withAlphaComponent(bright).cgColor,
        ]
        gradient.locations = [0, 0.3, 0.55, 0.8, 1]
    }

    func setMode(_ newMode: Mode) {
        guard newMode != mode else { return }
        mode = newMode
        applyAppearance()
        updateAnimation()
    }

    override func layout() {
        super.layout()
        let rect = bounds.insetBy(dx: 2, dy: 2)
        let path = CGPath(roundedRect: rect, cornerWidth: 11,
                          cornerHeight: 11, transform: nil)
        baseStroke.frame = bounds
        baseStroke.path = path
        gradient.frame = bounds
        maskShape.frame = bounds
        maskShape.path = path
        updateAnimation()
    }

    /// Flowing light: the conic gradient rotates and the dash
    /// phase marches, so light visibly travels the four edges.
    private func updateAnimation() {
        let reduceMotion = NSWorkspace.shared
            .accessibilityDisplayShouldReduceMotion
        let shouldAnimate = mode == .watching && !reduceMotion
            && window?.isVisible == true && bounds.width > 0
        guard shouldAnimate != animating else { return }
        animating = shouldAnimate
        gradient.removeAnimation(forKey: "flow-rotate")
        maskShape.removeAnimation(forKey: "flow-dash")
        guard shouldAnimate else { return }
        // Rotate the conic gradient's axis (not the layer —
        // the mask rectangle must stay put) so the bright
        // segment travels around the frame.
        let sweep = CAKeyframeAnimation(keyPath: "endPoint")
        sweep.values = (0...12).map { step -> NSValue in
            let angle = Double(step) / 12 * Double.pi * 2
            return NSValue(point: NSPoint(
                x: 0.5 + 0.5 * cos(angle), y: 0.5 + 0.5 * sin(angle)))
        }
        sweep.duration = 7
        sweep.repeatCount = .infinity
        gradient.add(sweep, forKey: "flow-rotate")
        let dash = CABasicAnimation(keyPath: "lineDashPhase")
        dash.fromValue = 0
        dash.toValue = -76
        dash.duration = 1.6
        dash.repeatCount = .infinity
        maskShape.add(dash, forKey: "flow-dash")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAnimation()
    }
}
