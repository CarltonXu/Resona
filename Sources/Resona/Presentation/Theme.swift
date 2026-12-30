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

    /// Global 9-tier typography scale anchored to macOS native legibility:
    /// - Reading prose (minutes, transcripts): 14pt
    /// - UI rows & navigation: 13pt–13.5pt
    /// - Actions, pills & metadata: 11.5pt–12pt (micro badges >= 10.5pt)
    enum TypeScale {
        // 1. Display / Hero
        static let heroLarge: Font = .system(size: 28, weight: .bold)
        static let heroMedium: Font = .system(size: 24, weight: .bold)
        static let heroTitle: Font = .system(size: 22, weight: .bold)
        static let brandTitle: Font = .system(size: 16, weight: .bold)

        // 2. Page / Modal Title
        static let pageTitle: Font = .system(size: 19, weight: .bold)
        static let pageSubtitleTitle: Font = .system(size: 16, weight: .semibold)

        // 3. Document Headings & Section Headers
        static let docH1: Font = .system(size: 17, weight: .bold)
        static let liveStatusTitle: Font = .system(size: 17, weight: .semibold)
        static let docH2: Font = .system(size: 15.5, weight: .semibold)
        static let sectionTitle: Font = .system(size: 14.5, weight: .semibold)

        // 4. Core Reading Body
        static let readingBody: Font = .system(size: 14, weight: .regular)
        static let readingBodyMedium: Font = .system(size: 14, weight: .medium)
        static let readingBodySemibold: Font = .system(size: 14, weight: .semibold)
        static let readingItalic: Font = .system(size: 14, weight: .regular).italic()
        static let compactReading: Font = .system(size: 13.5, weight: .regular)
        static let compactReadingSemibold: Font = .system(size: 13.5, weight: .semibold)

        // 5. UI Controls, List Rows & Secondary Prose
        static let listTitle: Font = .system(size: 13.5, weight: .medium)
        static let listTitleSemibold: Font = .system(size: 13.5, weight: .semibold)
        static let listRowRegular: Font = .system(size: 13.5, weight: .regular)
        static let uiControl: Font = .system(size: 13, weight: .regular)
        static let uiControlMedium: Font = .system(size: 13, weight: .medium)
        static let uiControlSemibold: Font = .system(size: 13, weight: .semibold)
        static let uiControlMono: Font = .system(size: 13, weight: .medium, design: .monospaced)
        static let codeBlock: Font = .system(size: 12.5, weight: .regular, design: .monospaced)
        static let tableHeader: Font = .system(size: 13, weight: .semibold)
        static let tableCell: Font = .system(size: 13, weight: .regular)

        // 6. Toolbar Actions, Tabs, Pills & Descriptions
        static let toolbarAction: Font = .system(size: 12, weight: .medium)
        static let toolbarActionRegular: Font = .system(size: 12, weight: .regular)
        static let toolbarActionSemibold: Font = .system(size: 12, weight: .semibold)
        static let toolbarActionBold: Font = .system(size: 12, weight: .bold)
        static let toolbarActionMono: Font = .system(size: 12, weight: .semibold).monospacedDigit()
        static let toolbarCode: Font = .system(size: 12, weight: .regular, design: .monospaced)

        // 7. Metadata, Timestamps & Supporting Footnotes (11.5pt floor)
        static let metaCaption: Font = .system(size: 11.5, weight: .regular)
        static let metaCaptionMedium: Font = .system(size: 11.5, weight: .medium)
        static let metaCaptionSemibold: Font = .system(size: 11.5, weight: .semibold)
        static let metaMono: Font = .system(size: 11.5, weight: .medium).monospacedDigit()
        static let metaCode: Font = .system(size: 11.5, weight: .regular, design: .monospaced)

        // 8. Micro Badges & Keycaps (strictly for tiny badges / counts / key tokens)
        static let microBadge: Font = .system(size: 10.5, weight: .semibold)
        static let microBadgeRegular: Font = .system(size: 10.5, weight: .regular)
        static let microBadgeBold: Font = .system(size: 10.5, weight: .bold)
        static let microBadgeMono: Font = .system(size: 10.5, weight: .semibold).monospacedDigit()
        static let microKeycap: Font = .system(size: 10.5, weight: .semibold, design: .monospaced)

        // 9. AppKit NSFont Counterparts
        static let readingBodyNS = NSFont.systemFont(ofSize: 14)
        static let translationNS = NSFont.systemFont(ofSize: 13)
        static let settingsFieldNS = NSFont.systemFont(ofSize: 13.5)
        static let settingsMonoNS = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        static let petInputNS = NSFont.systemFont(ofSize: 13.5)
    }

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

    private static let speakerPalette: [Color] = [
        accent,
        Color(red: 0.14, green: 0.62, blue: 0.85), // Sky Blue
        Color(red: 0.88, green: 0.45, blue: 0.25), // Warm Amber
        Color(red: 0.78, green: 0.30, blue: 0.65), // Rose Violet
        Color(red: 0.22, green: 0.65, blue: 0.45), // Sage Green
    ]

    /// Deterministic speaker color based on speakerID (stable across launches).
    static func speakerColor(for segment: Segment) -> Color {
        if segment.track == .mic && (segment.speakerID == nil || segment.speakerID?.hasPrefix("mic-") == true) {
            return memoAccent
        }
        guard let spk = segment.speakerID, !spk.isEmpty else {
            return segment.track == .system ? accent : memoAccent
        }
        var hash: UInt64 = 5381
        for byte in spk.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return speakerPalette[Int(hash % UInt64(speakerPalette.count))]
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

/// Unified translation target language picker shared across main window and overlay.
struct TranslationTargetPicker: View {
    @EnvironmentObject private var settings: AppSettings
    @Binding var language: String

    var body: some View {
        Picker("", selection: $language) {
            Text(settings.l10n.t("lang.auto")).tag("auto")
            Text("简体中文").tag("zh")
            Text("English").tag("en")
            Text("日本語").tag("ja")
            Text("한국어").tag("ko")
            Text("Español").tag("es")
            Text("ภาษาไทย").tag("th")
            Text("Français").tag("fr")
            Text("Deutsch").tag("de")
        }
        .labelsHidden()
        .controlSize(.small)
    }
}

/// Native macOS frosted glass backdrop for floating panels.
struct VisualEffectBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .active
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        applyCornerMask(to: view)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
        applyCornerMask(to: nsView)
    }

    private func applyCornerMask(to view: NSVisualEffectView) {
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = cornerRadius > 0
    }
}

/// Tactile primary pill button with brand gradient.
struct PrimaryPillButtonStyle: ButtonStyle {
    var tint: LinearGradient = Theme.accentGradient

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.TypeScale.toolbarActionSemibold)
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
            .font(Theme.TypeScale.toolbarAction)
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
                .font(Theme.TypeScale.toolbarAction)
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
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !active)) { context in
            Canvas { canvas, size in
                let offset = active
                    ? context.date.timeIntervalSinceReferenceDate * 4.2
                    : BrandLogoRenderer.staticWaveOffset
                let amp = size.height * (0.09 + 0.36 * min(max(level, 0), 1))
                for (phase, opacity, width) in [(Double.pi, 0.48, 1.8), (0.0, 1.0, 2.4)] {
                    var path = Path()
                    let steps = 72
                    for step in 0...steps {
                        let t = Double(step) / Double(steps)
                        let envelope = sin(t * Double.pi)
                        let y = size.height / 2
                            + sin(t * Double.pi * 3 + phase + offset) * amp * envelope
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

/// Programmatic brand artwork so Dock icon, menu-bar status icon,
/// and Settings General Version & Updates mark stay 100% unified.
enum BrandLogoRenderer {
    /// Center-crossing staggered wave angle (~π/2): matches the signature
    /// Settings General emblem without stacking both peaks on one vertical axis.
    static let staticWaveOffset: Double = Double.pi * 0.5

    /// Monochrome dual intersecting wave lines for macOS menu bar (`isTemplate = true`).
    static func menuBarImage(isRecording: Bool, isPaused: Bool) -> NSImage {
        let size = NSSize(width: 22, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let waveWidth: CGFloat = 17.5
            let startX = (rect.width - waveWidth) / 2
            let centerY = rect.height / 2
            let amp: CGFloat = isRecording && !isPaused ? 6.0 : 5.0
            let waves: [(Double, CGFloat, CGFloat)] = [
                (Double.pi, isPaused ? 0.32 : 0.45, 1.45),
                (0.0, isPaused ? 0.62 : 1.0, 1.95),
            ]
            for (phase, alpha, lineWidth) in waves {
                let path = CGMutablePath()
                let steps = 60
                for s in 0...steps {
                    let t = Double(s) / Double(steps)
                    let env = sin(t * Double.pi)
                    let x = startX + CGFloat(t) * waveWidth
                    let y = centerY - CGFloat(sin(t * Double.pi * 3 + phase + staticWaveOffset) * env) * amp
                    if s == 0 { path.move(to: CGPoint(x: x, y: y)) }
                    else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.black.withAlphaComponent(alpha).cgColor)
                ctx.setLineWidth(lineWidth)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.addPath(path)
                ctx.strokePath()
                ctx.restoreGState()
            }
            if isRecording && !isPaused {
                ctx.setFillColor(NSColor.black.cgColor)
                ctx.fillEllipse(in: CGRect(x: rect.width - 4.2, y: rect.height - 4.5, width: 3.4, height: 3.4))
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Canonical Dock icon matching Settings General's Version & Updates emblem (76×76 / 52×28).
    static func dockIconImage(pixelSize: CGFloat = 512) -> NSImage {
        let size = NSSize(width: pixelSize, height: pixelSize)
        return NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let inset = rect.width * (100.0 / 1024.0)
            let iconRect = rect.insetBy(dx: inset, dy: inset)
            let radius = iconRect.width * (20.0 / 76.0)
            let squircle = CGPath(
                roundedRect: iconRect,
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            )

            ctx.saveGState()
            ctx.addPath(squircle)
            ctx.clip()
            let colors = [
                CGColor(srgbRed: 0.36, green: 0.32, blue: 0.95, alpha: 1.0),
                CGColor(srgbRed: 0.62, green: 0.36, blue: 0.98, alpha: 1.0),
            ] as CFArray
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors,
                locations: [0.0, 1.0]
            ) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: iconRect.minX, y: iconRect.maxY),
                    end: CGPoint(x: iconRect.maxX, y: iconRect.minY),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
            ctx.restoreGState()

            // Centered ResonanceWave matching SettingsGeneral (52/76 width, 28/76 height, level 0.6).
            let waveWidth = iconRect.width * (52.0 / 76.0)
            let waveHeight = iconRect.height * (28.0 / 76.0)
            let amp = waveHeight * (0.09 + 0.36 * 0.6)
            let startX = iconRect.midX - waveWidth / 2
            let midY = iconRect.midY
            let scale = iconRect.width / 76.0
            let waves: [(Double, CGFloat, CGFloat)] = [
                (Double.pi, 0.48, 1.8 * scale),
                (0.0, 1.0, 2.4 * scale),
            ]
            for (phase, alpha, lineWidth) in waves {
                let path = CGMutablePath()
                let steps = 96
                for s in 0...steps {
                    let t = Double(s) / Double(steps)
                    let env = sin(t * Double.pi)
                    let x = startX + CGFloat(t) * waveWidth
                    let y = midY - CGFloat(sin(t * Double.pi * 3 + phase + staticWaveOffset) * env) * amp
                    if s == 0 { path.move(to: CGPoint(x: x, y: y)) }
                    else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.saveGState()
                ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha))
                ctx.setLineWidth(lineWidth)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.addPath(path)
                ctx.strokePath()
                ctx.restoreGState()
            }
            return true
        }
    }
}

/// Flow layout that wraps chips/pills onto subsequent rows when horizontal
/// space narrows instead of clipping trailing options out of sight.
struct WrappingFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        return arrange(maxWidth: maxWidth, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(maxWidth: bounds.width, subviews: subviews)
        for (index, subview) in subviews.enumerated() where index < result.frames.count {
            let frame = result.frames[index]
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
            totalWidth = max(totalWidth, x - horizontalSpacing)
        }
        return (CGSize(width: totalWidth, height: y + rowHeight), frames)
    }
}

struct LiveResonanceWave: View {
    @ObservedObject var meter: LiveMeterState
    var active: Bool = true
    var color: Color = Theme.accent

    var body: some View {
        ResonanceWave(
            level: max(meter.systemLevel, meter.micLevel),
            active: active,
            color: color
        )
    }
}

struct LiveElapsedText: View {
    @ObservedObject var meter: LiveMeterState
    var format: String? = nil

    var body: some View {
        Text(format.map { String(format: $0, meter.elapsedLabel) } ?? meter.elapsedLabel)
    }
}

struct LiveLevelBars: View {
    @ObservedObject var meter: LiveMeterState
    let isSystem: Bool
    let isOn: Bool
    let color: Color

    var body: some View {
        LevelBars(level: isOn ? (isSystem ? meter.systemLevel : meter.micLevel) : 0, color: color)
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
                    .font(Theme.TypeScale.toolbarActionSemibold)
                    .scaleEffect(isHovered && !isDisabled ? 1.12 : 1.0)
                Text(title)
                    .font(Theme.TypeScale.toolbarActionSemibold)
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
                .font(Theme.TypeScale.metaCaptionSemibold)
                .foregroundStyle(memoFocused ? Theme.memoAccent : Theme.accent)
                .lineLimit(1)
                .frame(width: 96)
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
                            .font(Theme.TypeScale.toolbarActionSemibold)
                            .foregroundStyle(Theme.memoAccent)
                            .scaleEffect(animate ? 1.08 : 1.0)
                    }
                    Text(title)
                        .font(Theme.TypeScale.toolbarActionSemibold)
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
        if let nsImage = Self.loadIcon(for: provider) {
            let isMonochrome = (provider == "openai" || provider == "ollama")
            Image(nsImage: nsImage)
                .resizable()
                .renderingMode(isMonochrome ? .template : .original)
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(isMonochrome ? Color.primary : Color.clear)
        } else {
            switch provider {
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

    private static func loadIcon(for provider: String) -> NSImage? {
        guard ["qwen", "deepseek", "openai", "anthropic", "ollama"].contains(provider) else {
            return nil
        }
        if let bundled = Bundle.main.resourceURL?
            .appendingPathComponent("ProviderIcons/\(provider).png"),
           let img = NSImage(contentsOf: bundled) {
            return img
        }
        let devPath = FileManager.default.currentDirectoryPath + "/Resources/ProviderIcons/\(provider).png"
        return NSImage(contentsOfFile: devPath)
    }
}
