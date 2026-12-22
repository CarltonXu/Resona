import AppKit
import SwiftUI

/// Resona visual language: refined neutral surfaces, indigo-violet brand
/// accents (#5C52F2 -> #9E5CFA), subtle borders, and native macOS glass
/// for floating surfaces.
enum Theme {
    static let accent = Color(red: 0.36, green: 0.32, blue: 0.95)
    static let accentSecondary = Color(red: 0.62, green: 0.36, blue: 0.98)
    static let memoAccent = Color(red: 0.11, green: 0.66, blue: 0.60)
    static let recordRed = Color(red: 0.95, green: 0.25, blue: 0.33)
    static let cardRadius: CGFloat = 14

    /// Adaptive surfaces: semantic system colors so light/dark and
    /// follow-system work seamlessly.
    static let surface = Color(nsColor: .controlBackgroundColor)
    static let window = Color(nsColor: .windowBackgroundColor)
    static let subtleFill = Color.primary.opacity(0.05)
    static let hairline = Color.primary.opacity(0.08)
    static let accentTint = accent.opacity(0.11)
    static let accentBorder = accent.opacity(0.28)

    static var accentGradient: LinearGradient {
        LinearGradient(
            colors: [accent, accentSecondary],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static var subtleAccentGradient: LinearGradient {
        LinearGradient(
            colors: [accent.opacity(0.14), accentSecondary.opacity(0.08)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

struct CardBackground: ViewModifier {
    var radius: CGFloat = Theme.cardRadius

    func body(content: Content) -> some View {
        content
            .background(
                Theme.surface,
                in: RoundedRectangle(cornerRadius: radius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.045), radius: 8, y: 2)
    }
}

extension View {
    func cardStyle(radius: CGFloat = Theme.cardRadius) -> some View {
        modifier(CardBackground(radius: radius))
    }
}

/// Native macOS frosted glass backdrop for floating panels.
struct VisualEffectBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .active

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

/// Tactile primary pill button with brand gradient.
struct PrimaryPillButtonStyle: ButtonStyle {
    var tint: LinearGradient = Theme.accentGradient

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(tint, in: Capsule())
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Subtle secondary pill/rounded button.
struct SoftButtonStyle: ButtonStyle {
    var destructive: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .foregroundStyle(destructive ? Theme.recordRed : .primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                destructive ? Theme.recordRed.opacity(0.11) : Theme.subtleFill,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        destructive ? Theme.recordRed.opacity(0.22) : Theme.hairline,
                        lineWidth: 1
                    )
            )
            .opacity(configuration.isPressed ? 0.78 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Animated level bars driven by live input RMS (bottom-aligned signal meter).
struct LevelBars: View {
    let level: Double
    var color: Color = Theme.accent

    var body: some View {
        HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(0..<5, id: \.self) { index in
                let threshold = Double(index + 1) / 5.0
                let active = level >= threshold * 0.65
                Capsule()
                    .fill(active ? AnyShapeStyle(color) : AnyShapeStyle(Theme.hairline))
                    .frame(width: 3, height: 4 + CGFloat(index) * 2.5)
            }
        }
        .frame(height: 14, alignment: .bottom)
        .animation(.easeOut(duration: 0.12), value: level)
    }
}

/// Refined toggle chip: uses subtle tinted fill + border when active so
/// secondary options never overpower the primary recording action.
struct PillToggle: View {
    let title: String
    let systemImage: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    isOn ? Theme.accentTint : Theme.subtleFill,
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .stroke(isOn ? Theme.accentBorder : Theme.hairline, lineWidth: 1)
                )
                .foregroundStyle(isOn ? Theme.accent : .secondary)
        }
        .buttonStyle(.plain)
    }
}

/// The brand mark in motion: two resonant sine waves (your voice + the
/// AI answering), amplitude driven by live input level. Used in the
/// status card, the collapsed floating capsule and empty states.
struct ResonanceWave: View {
    var level: Double
    var active: Bool = true
    var color: Color = Theme.accent

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !active)) { context in
            Canvas { canvas, size in
                let time = context.date.timeIntervalSinceReferenceDate
                let amp = size.height * (0.09 + 0.36 * min(max(level, 0), 1))
                for (phase, opacity, width) in [(0.0, 1.0, 2.4), (Double.pi, 0.48, 1.8)] {
                    var path = Path()
                    let steps = 72
                    for step in 0...steps {
                        let t = Double(step) / Double(steps)
                        let envelope = sin(t * Double.pi)
                        let y = size.height / 2
                            + sin(t * Double.pi * 3 + phase + time * 4.2) * amp * envelope
                        let point = CGPoint(x: t * size.width, y: y)
                        if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    canvas.stroke(
                        path,
                        with: .color(color.opacity(opacity)),
                        style: StrokeStyle(lineWidth: width, lineCap: .round)
                    )
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Music-player style animated equalizer bars driven by real audio
/// playback metering (`PlaybackController.playbackLevel`).
struct AudioSpectrumBars: View {
    var level: Double
    var isPlaying: Bool
    var color: Color = Theme.accent
    var barCount: Int = 5

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(0..<barCount, id: \.self) { index in
                    let norm = Double(index) / Double(max(barCount - 1, 1))
                    let envelope = sin(norm * Double.pi) * 0.5 + 0.5
                    let wave = isPlaying
                        ? 0.45 + 0.55 * sin(t * 8.5 + Double(index) * 1.15)
                        : 0.2
                    let heightFactor = isPlaying
                        ? max(0.18, min(1.0, (0.25 + level * 1.1) * envelope * (0.4 + 0.6 * wave)))
                        : 0.18
                    Capsule()
                        .fill(isPlaying ? color.opacity(0.55 + 0.45 * heightFactor)
                                        : Theme.hairline)
                        .frame(width: 3, height: max(4, 18 * heightFactor))
                }
            }
            .frame(height: 18)
        }
        .animation(.easeOut(duration: 0.1), value: level)
        .accessibilityHidden(true)
    }
}

/// Prominent action button with smooth hover highlight & subtle lift
/// (fixed layout bounds so surrounding views never jitter).
struct HoverExpandToolbarButton: View {
    let title: String
    let systemImage: String
    let isPrimary: Bool
    var accentColor: Color = Theme.memoAccent
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: systemImage)
                    .font(.callout.weight(.semibold))
                    .scaleEffect(isHovered && !isDisabled ? 1.12 : 1.0)
                Text(title)
                    .font(.callout.weight(.semibold))
            }
            .foregroundStyle(isPrimary ? .white : (isHovered ? accentColor : .primary))
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(
                isPrimary
                    ? AnyShapeStyle(Theme.accentGradient)
                    : AnyShapeStyle(isHovered ? accentColor.opacity(0.14) : Theme.surface),
                in: Capsule()
            )
            .overlay(
                Capsule().stroke(
                    isPrimary ? Color.white.opacity(isHovered ? 0.35 : 0.12)
                              : (isHovered ? accentColor.opacity(0.45) : Theme.hairline),
                    lineWidth: 1.2
                )
            )
            .shadow(
                color: isPrimary
                    ? Theme.accent.opacity(isHovered && !isDisabled ? 0.45 : 0.22)
                    : .black.opacity(isHovered ? 0.08 : 0.04),
                radius: isHovered ? 10 : 5,
                y: isHovered ? 3 : 2
            )
            .scaleEffect(isHovered && !isDisabled ? 1.04 : 1.0)
            .opacity(isDisabled ? 0.45 : 1.0)
            .contentShape(Capsule())
            .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isHovered)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(isDisabled)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

/// Fused dual-orb trigger: a primary Meeting orb with a satellite Memo orb
/// nestled at its bottom-right corner (with a clean surface cutout ring).
/// Hovering either orb expands it with an organic breathing aura while the
/// other gently shrinks, keeping the footprint compact (96×96).
struct DualOrbTrigger: View {
    let meetingTitle: String
    let memoTitle: String
    let memoDisabled: Bool
    let meetingHelp: String
    let memoHelp: String
    let onMeeting: () -> Void
    let onMemo: () -> Void

    enum HoveredOrb { case none, meeting, memo }
    @State private var hovered: HoveredOrb = .none

    var body: some View {
        let memoFocused = hovered == .memo && !memoDisabled
        let activeLabel = memoFocused ? memoTitle : meetingTitle

        VStack(spacing: 4) {
            ZStack {
                // Main Meeting orb
                fusedOrb(
                    systemImage: "mic.fill",
                    gradient: Theme.accentGradient,
                    baseColor: Theme.accent,
                    diameter: memoFocused ? 44 : 62,
                    isFocused: !memoFocused,
                    isHovered: hovered == .meeting,
                    isDisabled: false,
                    helpText: meetingHelp,
                    action: onMeeting
                ) { over in
                    hovered = over ? .meeting : (hovered == .meeting ? .none : hovered)
                }
                .offset(x: memoFocused ? -15 : -6, y: memoFocused ? -15 : -6)
                .zIndex(memoFocused ? 1 : 2)

                // Satellite Memo orb fused cleanly at bottom-right corner
                fusedOrb(
                    systemImage: "bolt.fill",
                    gradient: LinearGradient(
                        colors: memoDisabled
                            ? [Color.gray.opacity(0.65), Color.gray.opacity(0.5)]
                            : [Theme.memoAccent, Theme.accent],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    baseColor: memoDisabled ? .gray : Theme.memoAccent,
                    diameter: memoFocused ? 58 : 34,
                    isFocused: memoFocused,
                    isHovered: hovered == .memo,
                    isDisabled: memoDisabled,
                    helpText: memoHelp,
                    action: onMemo
                ) { over in
                    hovered = over ? .memo : (hovered == .memo ? .none : hovered)
                }
                .offset(x: memoFocused ? 10 : 18, y: memoFocused ? 10 : 18)
                .zIndex(3)
            }
            .frame(width: 96, height: 88)

            Text(activeLabel)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(memoFocused ? Theme.memoAccent : Theme.accent)
                .lineLimit(1)
                .frame(width: 88)
        }
        .animation(.spring(response: 0.30, dampingFraction: 0.74), value: hovered)
    }

    private func fusedOrb(
        systemImage: String,
        gradient: LinearGradient,
        baseColor: Color,
        diameter: CGFloat,
        isFocused: Bool,
        isHovered: Bool,
        isDisabled: Bool,
        helpText: String,
        action: @escaping () -> Void,
        onHoverChange: @escaping (Bool) -> Void
    ) -> some View {
        let animate = isHovered && !isDisabled
        let iconSize: CGFloat = max(14, diameter * 0.38)

        return Button(action: action) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animate)) { context in
                let t = animate ? context.date.timeIntervalSinceReferenceDate : 0
                let sx = animate ? 1.0 + 0.09 * sin(t * 2.4) : 1.0
                let sy = animate ? 1.0 + 0.09 * cos(t * 1.9 + 0.7) : 1.0
                let rot = animate ? Angle.degrees((t * 18).truncatingRemainder(dividingBy: 360)) : .zero

                ZStack {
                    Circle()
                        .fill(baseColor.opacity(animate ? 0.16 : 0.0))
                        .frame(width: diameter + 18, height: diameter + 18)
                        .scaleEffect(x: sx, y: sy)
                        .rotationEffect(rot)

                    Circle()
                        .fill(baseColor.opacity(isFocused && animate ? 0.22 : 0.0))
                        .frame(width: diameter + 10, height: diameter + 10)
                        .scaleEffect(x: sy, y: sx)

                    // Solid surface cutout so overlapping orbs interlock cleanly
                    Circle()
                        .fill(Theme.surface)
                        .frame(width: diameter + 5, height: diameter + 5)

                    Circle()
                        .fill(gradient)
                        .frame(width: diameter, height: diameter)
                        .shadow(
                            color: baseColor.opacity(isFocused && !isDisabled ? 0.35 : 0.16),
                            radius: isFocused ? 10 : 4,
                            y: isFocused ? 3 : 2
                        )

                    Image(systemName: systemImage)
                        .font(.system(size: iconSize, weight: .bold))
                        .foregroundStyle(.white.opacity(isDisabled ? 0.75 : 1.0))
                }
                .frame(width: diameter + 18, height: diameter + 18)
                .contentShape(Circle())
            }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(isDisabled)
        .help(helpText)
        .onHover(perform: onHoverChange)
    }
}

/// Big circular record button with an organic, gently undulating
/// multi-ring aura on hover (and while actively recording).
struct RecordTriggerButton: View {
    let isActive: Bool
    let isRecording: Bool
    var iconName: String = "mic.fill"
    var baseColor: Color = Theme.accent
    var gradient: LinearGradient = Theme.accentGradient
    let helpText: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let animate = isHovered || isRecording
        let activeColor = isActive ? Theme.recordRed : baseColor
        Button(action: action) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animate)) { context in
                let t = animate ? context.date.timeIntervalSinceReferenceDate : 0
                let w1 = animate ? 1.0 + 0.085 * sin(t * 2.4) : 1.0
                let h1 = animate ? 1.0 + 0.085 * cos(t * 1.9 + 0.7) : 1.0
                let w2 = animate ? 1.0 + 0.11 * cos(t * 1.7 + 1.4) : 1.0
                let h2 = animate ? 1.0 + 0.11 * sin(t * 2.2 + 0.4) : 1.0
                let rot = animate ? Angle.degrees((t * 18).truncatingRemainder(dividingBy: 360)) : .zero

                ZStack {
                    Circle()
                        .fill(activeColor.opacity(animate ? 0.10 : 0.0))
                        .frame(width: 86, height: 86)
                        .scaleEffect(x: w2, y: h2)
                        .rotationEffect(-rot)

                    Circle()
                        .fill(activeColor.opacity(isHovered || isActive ? 0.18 : 0.11))
                        .frame(width: 74, height: 74)
                        .scaleEffect(x: w1, y: h1)
                        .rotationEffect(rot)

                    Circle()
                        .fill(isActive
                              ? AnyShapeStyle(Theme.recordRed)
                              : AnyShapeStyle(gradient))
                        .frame(width: 60, height: 60)
                        .scaleEffect(isHovered ? 1.04 : 1.0)
                        .shadow(
                            color: activeColor.opacity(isHovered || isActive ? 0.42 : 0.28),
                            radius: isHovered ? 14 : 10,
                            y: 4
                        )

                    Image(systemName: isActive ? "stop.fill" : iconName)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                        .scaleEffect(isHovered ? 1.06 : 1.0)
                }
                .animation(.easeInOut(duration: 0.25), value: isHovered)
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: iconName)
            }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(helpText)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

/// Quick-memo button with the same natural, gently breathing aura on hover.
struct MemoTriggerButton: View {
    let title: String
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let animate = isHovered && !isDisabled
        Button(action: action) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animate)) { context in
                let t = animate ? context.date.timeIntervalSinceReferenceDate : 0
                let sx = animate ? 1.0 + 0.06 * sin(t * 2.5) : 1.0
                let sy = animate ? 1.0 + 0.06 * cos(t * 2.0 + 0.6) : 1.0

                HStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill(Theme.memoAccent.opacity(animate ? 0.22 : 0.12))
                            .frame(width: 28, height: 28)
                            .scaleEffect(x: sx, y: sy)
                        Image(systemName: "waveform.badge.mic")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Theme.memoAccent)
                            .scaleEffect(animate ? 1.08 : 1.0)
                    }
                    Text(title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(animate ? Theme.memoAccent : .primary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    animate ? Theme.memoAccent.opacity(0.10) : Theme.subtleFill,
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(
                        animate ? Theme.memoAccent.opacity(0.35) : Theme.hairline,
                        lineWidth: 1
                    )
                )
                .scaleEffect(animate ? 1.02 : 1.0)
                .opacity(isDisabled ? 0.45 : 1.0)
                .contentShape(Capsule())
                .animation(.easeInOut(duration: 0.22), value: isHovered)
            }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(isDisabled)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

/// Vector brand icons for AI providers (OpenAI, Anthropic, DeepSeek,
/// Qwen, Ollama) so onboarding and settings show real model marks.
struct ProviderLogo: View {
    let provider: String
    var size: CGFloat = 20

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.45, style: .continuous)
                .fill(brandColor.opacity(0.14))
                .frame(width: size * 1.7, height: size * 1.7)
            mark
                .frame(width: size, height: size)
        }
    }

    var brandColor: Color {
        switch provider {
        case "qwen": return Color(red: 0.38, green: 0.36, blue: 0.93)      // Qwen Indigo
        case "deepseek": return Color(red: 0.30, green: 0.42, blue: 1.00)  // DeepSeek Blue
        case "openai": return Color(red: 0.06, green: 0.64, blue: 0.50)    // OpenAI Emerald
        case "anthropic": return Color(red: 0.85, green: 0.47, blue: 0.34) // Claude Terracotta
        case "ollama": return Color.primary
        case "custom": return Theme.accentSecondary
        default: return .secondary
        }
    }

    @ViewBuilder
    private var mark: some View {
        switch provider {
        case "openai":
            // 6-petal interlocking hex knot
            Canvas { ctx, sz in
                let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
                let r = sz.width * 0.26
                for i in 0..<6 {
                    let angle = Double(i) * Double.pi / 3.0
                    let p = CGPoint(
                        x: c.x + cos(angle) * r * 0.72,
                        y: c.y + sin(angle) * r * 0.72
                    )
                    let rect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
                    ctx.stroke(
                        Path(ellipseIn: rect),
                        with: .color(brandColor),
                        lineWidth: max(1.3, sz.width * 0.085)
                    )
                }
            }
        case "anthropic":
            // Claude starburst rays
            Canvas { ctx, sz in
                let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
                let outer = sz.width * 0.46
                for i in 0..<8 {
                    let angle = Double(i) * Double.pi / 4.0 + (i % 2 == 0 ? 0.08 : -0.08)
                    let len = i % 2 == 0 ? outer : outer * 0.76
                    var p = Path()
                    p.move(to: c)
                    p.addLine(to: CGPoint(x: c.x + cos(angle) * len,
                                          y: c.y + sin(angle) * len))
                    ctx.stroke(
                        p,
                        with: .color(brandColor),
                        style: StrokeStyle(lineWidth: max(1.6, sz.width * 0.11),
                                           lineCap: .round)
                    )
                }
            }
        case "deepseek":
            // DeepSeek stylized whale/wave silhouette
            Canvas { ctx, sz in
                var p = Path()
                let w = sz.width, h = sz.height
                p.move(to: CGPoint(x: w * 0.12, y: h * 0.58))
                p.addCurve(
                    to: CGPoint(x: w * 0.86, y: h * 0.44),
                    control1: CGPoint(x: w * 0.30, y: h * 0.18),
                    control2: CGPoint(x: w * 0.68, y: h * 0.18)
                )
                p.addCurve(
                    to: CGPoint(x: w * 0.12, y: h * 0.58),
                    control1: CGPoint(x: w * 0.78, y: h * 0.84),
                    control2: CGPoint(x: w * 0.34, y: h * 0.84)
                )
                ctx.fill(p, with: .color(brandColor))
                let eye = CGRect(x: w * 0.62, y: h * 0.42, width: w * 0.1, height: w * 0.1)
                ctx.fill(Path(ellipseIn: eye), with: .color(.white))
            }
        case "qwen":
            // Qwen 4-point diamond star
            Canvas { ctx, sz in
                let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
                let r = sz.width * 0.45
                let inner = sz.width * 0.16
                var p = Path()
                for i in 0..<8 {
                    let angle = Double(i) * Double.pi / 4.0 - Double.pi / 2.0
                    let rad = i % 2 == 0 ? r : inner
                    let pt = CGPoint(x: c.x + cos(angle) * rad, y: c.y + sin(angle) * rad)
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                p.closeSubpath()
                ctx.fill(p, with: .color(brandColor))
            }
        case "ollama":
            // Ollama minimalist llama head
            Canvas { ctx, sz in
                let w = sz.width, h = sz.height
                var head = Path()
                head.addRoundedRect(in: CGRect(x: w * 0.24, y: h * 0.32, width: w * 0.52, height: h * 0.54),
                                    cornerSize: CGSize(width: w * 0.22, height: w * 0.22))
                head.addRoundedRect(in: CGRect(x: w * 0.26, y: h * 0.10, width: w * 0.14, height: h * 0.30),
                                    cornerSize: CGSize(width: w * 0.07, height: w * 0.07))
                head.addRoundedRect(in: CGRect(x: w * 0.60, y: h * 0.10, width: w * 0.14, height: h * 0.30),
                                    cornerSize: CGSize(width: w * 0.07, height: w * 0.07))
                ctx.stroke(head, with: .color(brandColor),
                           lineWidth: max(1.4, w * 0.085))
                ctx.fill(Path(ellipseIn: CGRect(x: w * 0.36, y: h * 0.50, width: w * 0.09, height: w * 0.09)),
                         with: .color(brandColor))
                ctx.fill(Path(ellipseIn: CGRect(x: w * 0.55, y: h * 0.50, width: w * 0.09, height: w * 0.09)),
                         with: .color(brandColor))
            }
        case "custom":
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: size * 0.85, weight: .semibold))
                .foregroundStyle(brandColor)
        default:
            Image(systemName: "minus.circle")
                .font(.system(size: size * 0.85, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }
}
