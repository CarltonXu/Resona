// GooPetView.swift — Tako-style goo soft-body pet, Resona colours.
//
// Form, motion and expressions follow Tako (github.com/JoeSangAI/Tako,
// MIT) as closely as Resona's fixed panel allows: one liquid blob —
// body, legs, attach strands and the reaching arm drawn into a
// single layer that is gaussian-blurred and alpha-thresholded so
// every part fuses like liquid; a 28-point spring skin with
// neighbour coupling, splat/puddle flattening and a tall
// yawn-stretch; three strands that feel for a candidate edge while
// carried, shoot out one by one on the latch, thin and snap one by
// one when pulled off (leaving stains), and a head turned side-on
// to the window it holds. The face is Tako's: big asymmetric eyes
// with eye-shade, heavy lids, irregular blink, happy arcs, sleep
// curves, dizzy spirals, and the full mouth set (wide open smile,
// oops frown, guilty whistle, smirk, puddle flat, sleep o, yawn,
// dizzy wave, chomp teeth, grabbed O, thinking smile). Idle life:
// yawn-stretch, hop, glance, smirk, puddle, peek, high-five and
// doodle scenes, attached glances and window pats, an arm that
// sneaks toward a still cursor and looks guilty when caught.
// Colours are Resona's: indigo goo, cyan glowing headphone fused
// into the goo as the state indicator. Adapted under Tako's MIT
// licence — see NOTICE. Behaviour boundaries (never crawl while
// recording, activity switch, attach perception, double-click
// confirm, drop feeding) stay in OctopusPetController /
// PresentationCore; pure mood/strand/particle logic is there too
// and unit-tested. The panel is fixed-size and this view never
// negotiates size with its hosting view.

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
    /// Inside/outside perch: flips strand/face direction when
    /// the pet perches inside a screen-edge window.
    var attachedSide: AttachSide = .outside
    /// Candidate edge while carried near one: strands feel for it.
    var previewEdge: AttachEdge? = nil
    var previewSide: AttachSide = .outside
    var previewStrength: Double = 0
    /// While an attached pet is being pulled off: body-centre to
    /// anchor distance per strand, and the unit direction from the
    /// body toward the anchors (screen coords, y-up).
    var strandLengths: [Double] = []
    var strandDirection: CGSize = .zero
    var gazeOffset: CGSize = .zero
    var squash: Double = 1
    var tentacleLagX: Double = 0
    var faceSlosh: CGSize = .zero
    var crawlPhase: Double = 0
    var level: Double = 0
    /// Panel velocity (pt/s, y-up) for leg streaming and looks.
    var velocity: CGSize = .zero
    /// Cursor offset from the body centre (pt, y-up); zero when far.
    var cursorOffset: CGSize = .zero
    var activityLively = true
    var isMenuOpen = false
    /// Effective outfit (choice + festival resolved by the
    /// view via PetWardrobe.pick); nil is bare.
    var outfit: PetOutfit? = nil
    /// Character-grab event: sequence + sample of the changed
    /// OCR frame's real text (transient, never persisted).
    var charGrabSeq = 0
    var charGrabSample = ""
    // Event counters: a change is one event (poke, pat, impact…).
    var pokeCount = 0
    var patCount = 0
    var impactCount = 0
    var impactNormal: CGSize = .zero
    var impactSpeed: Double = 0
    var impactIsFloor = true
    var dropCount = 0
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
    private let liquid = CALayer()          // indigo goo: body+legs+strands+arm
    private let bodyLayer = CAShapeLayer()
    private let legsLayer = CAShapeLayer()
    private let armsLayer = CAShapeLayer()
    private let strandLayers = (0..<3).map { _ in CAShapeLayer() }
    private let cyanLiquid = CALayer()      // headphone, fused the same way
    private let bandLayer = CAShapeLayer()
    private let cupL = CAShapeLayer(), cupR = CAShapeLayer()
    private let shade = CAGradientLayer()
    private let shadeMask = CALayer()
    private let shadeBody = CAShapeLayer(), shadeLimbs = CAShapeLayer()
    private let gloss = CAShapeLayer()
    private let rim = CAShapeLayer()
    private let eyeL = CAShapeLayer(), eyeR = CAShapeLayer()
    private let eyeShadeL = CAShapeLayer(), eyeShadeR = CAShapeLayer()
    private let pupilL = CAShapeLayer(), pupilR = CAShapeLayer()
    private let sparkL = CAShapeLayer(), sparkR = CAShapeLayer()
    private let lidL = CAShapeLayer(), lidR = CAShapeLayer()
    private let swirl = CAShapeLayer()
    private let blushL = CAShapeLayer(), blushR = CAShapeLayer()
    private let mouth = CAShapeLayer()
    private let sprout = CAShapeLayer()
    private let hatCone = CAShapeLayer()
    private let hatBrim = CAShapeLayer()
    private let hatPom = CAShapeLayer()
    // Wardrobe pieces (drawOutfit): corgi ears/hood, Santa
    // bell/scarf/fairy lights, whale tail/apron/spout.
    private let outfitBack = CAShapeLayer()   // whale tail, behind goo
    private let earL = CAShapeLayer(), earR = CAShapeLayer()
    private let earInnerL = CAShapeLayer(), earInnerR = CAShapeLayer()
    private let hood = CAShapeLayer()
    private let bell = CAShapeLayer()
    private let scarf = CAShapeLayer(), scarfTail = CAShapeLayer()
    private let scarfStripe = CAShapeLayer()
    private let apron = CAShapeLayer(), apronMark = CAShapeLayer()
    private let spout = CAShapeLayer()
    private let lightLayers = (0..<4).map { _ in CAShapeLayer() }
    /// Character-grab tentacle (fused into the liquid) and the
    /// flying glyphs above everything.
    private let grabLayer = CAShapeLayer()
    private let glyphLayers = (0..<PetCharGrab.maxCharacters)
        .map { _ in CATextLayer() }
    private let badge = CAShapeLayer()
    private let bitsLayer = CAShapeLayer()
    private let inkLayer = CAShapeLayer()
    private let idleLines = CAShapeLayer()
    private let idleInk = CAShapeLayer()
    private let zLayer = CAShapeLayer()

    private var state = GooPetState()
    private var skin: GooSkin?
    private var strands = GooStrands()
    private var mood = PetMoodMachine()
    private var particles = PetParticles()
    private var clock: Double = 0
    private var lastTick: CFTimeInterval = 0
    private var displayLink: CADisplayLink?
    private var blink: Double = 0
    private var nextBlink: Double = 2.5
    private var lid: Double = 1
    private var heavy: Double = 0
    private var sproutPop: Double = 0
    private var sproutPopV: Double = 0
    private var gaze = PetPoint.zero
    private var turn: Double = 0
    private var creep: Double = 0
    private var hoverTime: Double = 0
    private var leanCurrent = PetPoint.zero
    private var cursorStillTime: Double = 0
    private var lastCursorOffset = CGSize.zero
    private var hopOffset: Double = 0
    private var hopVelocity: Double = 0
    private var peekOffset: Double = 0
    private var peekSide: Double = 1
    private var splatAmount: Double = 0
    private var splatNormal = PetPoint(x: 0, y: 1)
    private var splatUntil: Double = 0
    private var localPop: Double = 0
    // Reaching arm (one leg, or the middle strand while attached).
    private var armTip = PetPoint.zero
    private var armTipV = PetPoint.zero
    private var armOut: Double = 0
    private var armArrived = false
    private var armThick: Double = 1
    private var armThickV: Double = 0
    private var armLeg = 3
    private var armPatUntil: Double = 0
    private var armPatGoal: PetPoint?
    private var doodleShape = 0
    private var doodleDone = false
    private var highFiveTouched = false
    // Event edge detection.
    private var wasWatching = false
    private var wasPreview = false
    private var wasDropTargeted = false
    private var wasSprout = false
    private var wasUpdate = false
    private var lastPokeCount = 0
    private var lastPatCount = 0
    private var lastImpactCount = 0
    private var lastDropCount = 0
    private var lastPace: PetPace?
    // Character grab in flight (PetCharGrab timeline).
    private var lastGrabSeq = 0
    private var grabStart: Double? = nil
    private var grabChars: [Character] = []
    private var grabDirection = PetPoint(x: 1, y: 0)
    private var grabScale: Double = 1

    private let radius: Double = 30
    /// Body centre before hop/peek offsets. Stance is Tako's:
    /// feet 1.6 radii below the centre.
    private var baseCenter: PetPoint {
        PetPoint(x: Double(bounds.midX), y: Double(bounds.height) * 0.46)
    }
    private var center: PetPoint {
        PetPoint(x: baseCenter.x + peekOffset,
                  y: baseCenter.y + hopOffset
                    - (mood.isPuddle ? radius * 0.30 : 0))
    }
    private var groundY: Double { baseCenter.y - radius * 1.6 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        let root = layer!
        root.isOpaque = false
        root.backgroundColor = NSColor.clear.cgColor

        ground.fillColor = nil
        ground.shadowColor = NSColor.black.cgColor
        ground.shadowOpacity = 0.32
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
        liquid.filters = gooFilters(blur: 2.6)
        root.addSublayer(liquid)
        for strand in strandLayers {
            strand.fillColor = Self.goo
            liquid.addSublayer(strand)
        }
        armsLayer.fillColor = Self.goo
        liquid.addSublayer(armsLayer)
        grabLayer.fillColor = Self.goo
        liquid.addSublayer(grabLayer)
        legsLayer.fillColor = Self.goo
        liquid.addSublayer(legsLayer)
        bodyLayer.fillColor = Self.goo
        liquid.addSublayer(bodyLayer)

        cyanLiquid.filters = gooFilters(blur: 2.2)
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

        // Wardrobe (Tako-style outfits, Resona's drawing):
        // pieces above the headphone band, below the face;
        // scarf/apron ride the body front, the whale tail
        // grows behind the goo. Colours set per outfit in
        // drawOutfit.
        root.insertSublayer(outfitBack, below: liquid)
        for layer in [earL, earR, earInnerL, earInnerR, hood,
                      hatCone, hatBrim, hatPom, bell, spout] {
            root.addSublayer(layer)
        }

        // Radial light from upper-left, masked to body+limbs.
        shade.type = .radial
        shade.colors = [NSColor(white: 1, alpha: 0.16).cgColor,
                        NSColor(white: 1, alpha: 0.05).cgColor,
                        NSColor(white: 1, alpha: 0).cgColor]
        shade.locations = [0, 0.45, 1]
        shadeBody.fillColor = NSColor.black.cgColor
        shadeLimbs.fillColor = NSColor.black.cgColor
        shadeMask.addSublayer(shadeBody)
        shadeMask.addSublayer(shadeLimbs)
        shade.mask = shadeMask
        root.addSublayer(shade)

        gloss.fillColor = NSColor(white: 1, alpha: 0.62).cgColor
        rim.fillColor = NSColor(srgbRed: 0.45, green: 0.85, blue: 1,
                                alpha: 0.35).cgColor
        for eye in [eyeL, eyeR] { eye.fillColor = NSColor.white.cgColor }
        for eyeShade in [eyeShadeL, eyeShadeR] {
            eyeShade.fillColor = NSColor(white: 0.82, alpha: 1).cgColor
        }
        for pupil in [pupilL, pupilR] { pupil.fillColor = Self.ink }
        for spark in [sparkL, sparkR] { spark.fillColor = NSColor.white.cgColor }
        for lidLayer in [lidL, lidR] { lidLayer.fillColor = Self.goo }
        swirl.fillColor = nil
        swirl.strokeColor = Self.ink
        swirl.lineCap = .round
        for blush in [blushL, blushR] {
            blush.fillColor = NSColor(srgbRed: 1, green: 0.55, blue: 0.65,
                                      alpha: 0.45).cgColor
        }
        mouth.fillColor = NSColor.white.cgColor
        sprout.fillColor = NSColor(srgbRed: 0.25, green: 0.80, blue: 0.35,
                                   alpha: 1).cgColor
        badge.fillColor = NSColor.systemOrange.cgColor
        bitsLayer.fillColor = Self.gooDark
        inkLayer.fillColor = NSColor(srgbRed: 0.08, green: 0.07,
                                     blue: 0.35, alpha: 0.20).cgColor
        idleLines.fillColor = nil
        idleLines.strokeColor = Self.gooDark
        idleLines.lineCap = .round
        idleLines.lineJoin = .round
        idleInk.fillColor = Self.gooDark
        zLayer.fillColor = nil
        zLayer.strokeColor = NSColor(srgbRed: 0.30, green: 0.92, blue: 1,
                                     alpha: 0.75).cgColor
        zLayer.lineWidth = 1.6
        zLayer.lineCap = .round
        for layer in [inkLayer, idleLines, idleInk, gloss, rim, blushL,
                      blushR, eyeL, eyeR, eyeShadeL, eyeShadeR, pupilL,
                      pupilR, sparkL, sparkR, swirl, lidL, lidR, mouth,
                      sprout, badge, bitsLayer] {
            root.addSublayer(layer)
        }
        root.addSublayer(zLayer)
        // Body-front outfit pieces over the shade and face
        // layers, drawn low on the body, clear of eyes/mouth.
        for layer in [scarf, scarfTail, scarfStripe, apron,
                      apronMark] + lightLayers {
            root.addSublayer(layer)
        }
        for glyph in glyphLayers {
            glyph.font = NSFont.boldSystemFont(ofSize: 13)
                .fontName as CFString
            glyph.fontSize = 13
            glyph.alignmentMode = .center
            glyph.foregroundColor = NSColor(
                srgbRed: 0.55, green: 0.95, blue: 1, alpha: 1).cgColor
            glyph.shadowColor = NSColor(
                srgbRed: 0.10, green: 0.08, blue: 0.42, alpha: 1).cgColor
            glyph.shadowOffset = .zero
            glyph.shadowRadius = 3
            glyph.shadowOpacity = 0.9
            glyph.isHidden = true
            root.addSublayer(glyph)
        }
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
            lastPace = nil
            updatePace()
        } else if window == nil {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    // MARK: - State in, events out

    func apply(_ newState: GooPetState) {
        let previousEdge = state.attachedEdge
        state = newState
        if newState.isWatching != wasWatching {
            wasWatching = newState.isWatching
            if newState.isWatching {
                // Latch: strands shoot out, the side against the
                // glass flattens, it pops with pleasure.
                strands.stick()
                if let edge = newState.attachedEdge {
                    skin?.squashTowards(side: edgeDirection(edge, side: newState.attachedSide),
                                        strength: 150)
                }
                localPop = max(localPop, 0.7)
            } else {
                // Torn off: strands snap home, stains stay on the
                // glass, a spray of goo, a whole-body kick.
                for i in 0..<3 where strands.stuck[i] {
                    particles.stain(at: anchorPoint(i, edge: previousEdge))
                }
                strands.tearOff()
                particles.spray(at: center, count: 3, speed: 150,
                                along: PetPoint(x: -edgeDirection(
                                    previousEdge).x, y: 0.4),
                                randoms: randoms(3))
                skin?.kickAll(strength: 120, phase: Double.random(in: 0...6.28))
            }
        }
        let previewing = newState.previewEdge != nil && !newState.isWatching
        if previewing && !wasPreview {
            // Coming into reach of an edge: a little start.
            skin?.kickAll(strength: 34, phase: Double.random(in: 0...6.28))
        }
        wasPreview = previewing
        if previewing {
            strands.setPreview(strength: newState.previewStrength)
        } else if strands.preview != nil {
            strands.setPreview(strength: nil)
        }
        if newState.isDropTargeted && !wasDropTargeted {
            localPop = max(localPop, 1)   // feed it: eyes widen
        }
        wasDropTargeted = newState.isDropTargeted
        if newState.hasSprout && !wasSprout && !isSleeping {
            mood.celebrate()
            localPop = max(localPop, 0.6)
            skin?.kickAll(strength: 110, phase: Double.random(in: 0...6.28))
            if behaviourIsResting && !newState.isRecording { startHop(velocity: 230) }
        }
        wasSprout = newState.hasSprout
        if newState.hasUpdate && !wasUpdate { localPop = max(localPop, 0.7) }
        wasUpdate = newState.hasUpdate
        if newState.pokeCount != lastPokeCount {
            lastPokeCount = newState.pokeCount
            poked()
        }
        if newState.patCount != lastPatCount {
            lastPatCount = newState.patCount
            mood.celebrate()
            skin?.kickAll(strength: 80, phase: Double.random(in: 0...6.28))
        }
        if newState.impactCount != lastImpactCount {
            lastImpactCount = newState.impactCount
            impacted(normal: PetPoint(x: Double(newState.impactNormal.width),
                                     y: Double(newState.impactNormal.height)),
                     speed: newState.impactSpeed,
                     isFloor: newState.impactIsFloor)
        }
        if newState.dropCount != lastDropCount {
            lastDropCount = newState.dropCount
            skin?.kickAll(strength: 150, phase: Double.random(in: 0...6.28))
            mood.celebrate()
        }
        if newState.charGrabSeq != lastGrabSeq {
            lastGrabSeq = newState.charGrabSeq
            startCharGrab(newState)
        }
        updatePace()
    }

    /// A changed OCR frame: stretch toward the content and
    /// fly a few of its real characters home (PetCharGrab).
    /// Quiet activity and Reduce Motion stay still; while
    /// recording the grab shrinks instead of vanishing.
    private func startCharGrab(_ newState: GooPetState) {
        let reduceMotion = NSWorkspace.shared
            .accessibilityDisplayShouldReduceMotion
        guard PetCharGrab.shouldPlay(
                activityLively: newState.activityLively,
                reduceMotion: reduceMotion,
                isWatching: newState.isWatching),
              !isSleeping, !isDragged,
              let edge = newState.attachedEdge else { return }
        let chars = PetCharGrab.characters(
            from: newState.charGrabSample,
            limit: PetCharGrab.characterLimit(
                isRecording: newState.isRecording))
        guard !chars.isEmpty else { return }
        grabChars = chars
        grabDirection = contentDirection(edge)
        grabScale = newState.isRecording ? 0.85 : 1
        grabStart = clock
    }

    private func randoms(_ n: Int) -> [Double] {
        (0..<n).map { _ in Double.random(in: 0..<1) }
    }

    private var isSleeping: Bool { state.behaviour == .sleeping }
    private var isDragged: Bool { state.behaviour == .dragged }
    private var isThrown: Bool { state.behaviour == .thrown }
    private var isCrawling: Bool {
        if case .crawling = state.behaviour { return true }
        return false
    }
    private var crawlDirection: Double {
        if case .crawling(let direction) = state.behaviour { return direction }
        return 0
    }
    private var behaviourIsResting: Bool {
        state.behaviour == .idle || state.behaviour == .perched
    }

    /// Direction from the body toward the window it holds (or
    /// would hold): attached to the window's left edge, the pet
    /// sits left of it and reaches right, and so on.
    private func edgeDirection(_ edge: AttachEdge?,
                               side: AttachSide = .outside) -> PetPoint {
        let outward: PetPoint
        switch edge ?? .left {
        case .left: outward = PetPoint(x: 1, y: 0)
        case .right: outward = PetPoint(x: -1, y: 0)
        case .top: outward = PetPoint(x: 0, y: -1)
        case .bottom: outward = PetPoint(x: 0, y: 1)
        }
        // Perched inside the window, the edge it grips lies
        // the other way (strands/squash use this).
        return side == .inside ? outward * -1 : outward
    }

    /// Direction of the window *content* it watches: face and
    /// arm look this way on both perches (inside the left edge,
    /// content is to the right even though the grip is left).
    private func contentDirection(_ edge: AttachEdge?) -> PetPoint {
        edgeDirection(edge, side: .outside)
    }

    private func poked() {
        guard !isSleeping else { return }
        let toward = PetPoint(x: Double(state.cursorOffset.width),
                              y: Double(state.cursorOffset.height)).unit
        switch mood.poke(randomUnit: Double.random(in: 0..<1)) {
        case .squashTowards:
            skin?.squashTowards(side: toward, strength: 120)
        case .bounceLook:
            skin?.kickAll(strength: 55, phase: Double.random(in: 0...6.28))
        case .hop:
            if behaviourIsResting { startHop(velocity: 170) }
            skin?.kickAll(strength: 40, phase: Double.random(in: 0...6.28))
        case .stretchLook:
            break   // tall + look are in the mood machine
        case .inkPuff:
            particles.spray(at: center + toward * radius, count: 3,
                            speed: 70, along: toward * -1,
                            randoms: randoms(3))
            skin?.kickAll(strength: 30, phase: Double.random(in: 0...6.28))
        }
    }

    private func impacted(normal: PetPoint, speed: Double, isFloor: Bool) {
        if isFloor {
            skin?.kickAll(strength: min(speed * 0.14, 130),
                          phase: Double.random(in: 0...6.28))
            if speed > 420 {
                particles.spray(at: PetPoint(x: center.x, y: groundY + 2),
                                count: 3, speed: speed * 0.2,
                                along: PetPoint(x: 0, y: 1),
                                randoms: randoms(3))
                localPop = max(localPop, 0.5)
            }
            if speed > 1500 { mood.makeDizzy(seconds: 1.6) }
        } else if speed > PetPhysicsState.splatSpeed {
            // Splat: flattened against the glass, oozing, dizzy.
            splatNormal = normal.unit
            splatUntil = clock + (normal.y < 0 ? 0.9 : 2.3)
            localPop = max(localPop, 0.8)
            skin?.kickAll(strength: 160, phase: Double.random(in: 0...6.28))
            particles.spray(at: center + normal.unit * radius, count: 4,
                            speed: 240, along: normal.unit * -1,
                            randoms: randoms(4))
            mood.makeDizzy(seconds: normal.y < 0 ? 1.8 : 3)
        } else {
            skin?.squashTowards(side: normal.unit * -1, strength: 90)
        }
    }

    private func startHop(velocity: Double) {
        if hopOffset <= 0.5 { hopVelocity = velocity }
    }

    private func updatePace() {
        guard let link = displayLink else { return }
        let pace = PetFramePolicy.pace(
            behaviour: state.behaviour,
            isRecording: state.isRecording,
            isHovered: state.isHovered,
            isDropTargeted: state.isDropTargeted,
            isAttached: state.isWatching,
            strandsMoving: !strands.isSettled || !particles.isEmpty,
            moodActive: mood.isHappy || mood.isDizzy || mood.isGuilty
                || mood.isOops || mood.isPuddle || mood.isYawning
                || mood.isPeeking || mood.scene != nil
                || hopOffset > 0.5 || splatAmount > 0.01
                || grabStart != nil,
            reaching: armOut > 3)
        guard pace != lastPace else { return }
        lastPace = pace
        let fps = pace.framesPerSecond
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: Float(max(4, fps / 2)), maximum: Float(fps),
            preferred: Float(fps))
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if window?.isVisible != true { lastTick = now; return }
        let rawDt = max(now - lastTick, 0)
        lastTick = now
        // Slow tiers step coarsely in sub-steps so springs hold.
        var remaining = min(rawDt, 0.25)
        clock += remaining
        while remaining > 0 {
            let dt = min(remaining, 1.0 / 60.0)
            step(dt: dt)
            remaining -= dt
        }
        draw()
        updatePace()
    }

    // MARK: - Stepping

    private func step(dt: Double) {
        if skin == nil {
            skin = GooSkin(center: center, radius: radius)
            armTip = armRest()
        }
        localPop = max(0, localPop - dt * 1.3)
        hoverTime = state.isHovered && !isDragged ? hoverTime + dt : 0
        let cursorMoved = hypot(state.cursorOffset.width - lastCursorOffset.width,
                                state.cursorOffset.height - lastCursorOffset.height) > 2
        cursorStillTime = cursorMoved ? 0 : cursorStillTime + dt
        lastCursorOffset = state.cursorOffset
        if mood.isPuddle, state.isHovered || cursorNear(radius + 40) {
            if mood.disturbPuddle() {
                startHop(velocity: 240)
                skin?.kickAll(strength: 70, phase: Double.random(in: 0...6.28))
                particles.squirt(from: center,
                                 awayFrom: center + PetPoint(
                                    x: Double(state.cursorOffset.width),
                                    y: Double(state.cursorOffset.height)),
                                 randoms: randoms(32))
            }
        }

        // Mood and idle mischief. Eligibility is the boundary:
        // lively only, never while recording / menu / dragged.
        let free = state.activityLively && behaviourIsResting
            && !state.isRecording && !state.isMenuOpen
            && !state.isHovered && !state.isDropTargeted
            && !state.isWatching && !state.isThinking && !state.isWhispering
        let attached = state.activityLively && state.isWatching
            && !state.isRecording && !state.isMenuOpen && !isDragged
        if let act = mood.tick(
            dt: dt,
            context: PetMoodContext(mayPlayFree: free,
                                    mayPlayAttached: attached,
                                    isSleeping: isSleeping,
                                    playForbidden: state.isRecording
                                        || !state.activityLively),
            randomUnit: Double.random(in: 0..<1)) {
            perform(act)
        }
        if isDragged, mood.feedDragVelocityX(Double(state.velocity.width)) {
            particles.spray(at: center, count: 3, speed: 230,
                            along: PetPoint(x: Double(state.velocity.width),
                                            y: 0).unit,
                            randoms: randoms(3))
            skin?.kickAll(strength: 120, phase: Double.random(in: 0...6.28))
        }

        // Hop offset (visual; the panel stays put).
        if hopOffset > 0 || hopVelocity > 0 {
            hopVelocity -= 1700 * dt
            hopOffset += hopVelocity * dt
            if hopOffset <= 0 {
                hopOffset = 0
                hopVelocity = 0
                skin?.kickAll(strength: 46, phase: Double.random(in: 0...6.28))
            }
        }
        // Peek: sidle toward an edge, duck further when hovered.
        let peekTarget = mood.isPeeking
            ? peekSide * radius * (state.isHovered ? 1.5 : 0.8) : 0
        peekOffset += (peekTarget - peekOffset) * min(1, dt * 6)
        // Splat amount ramps in fast, out slow.
        let splatGoal = clock < splatUntil || mood.isPuddle ? 1.0 : 0.0
        splatAmount += (splatGoal - splatAmount)
            * min(1, dt * (splatGoal > splatAmount ? 26 : 6))
        if mood.isPuddle { splatNormal = PetPoint(x: 0, y: 1) }
        // Creep ramps with crawling.
        creep += ((isCrawling ? 1 : 0) - creep) * min(1, dt * 3)
        // Head turn: side-on to the held window, a little toward
        // the crawl direction, facing out otherwise.
        let turnGoal: Double
        if state.isWatching, let edge = state.attachedEdge {
            turnGoal = contentDirection(edge).x * PetFaceTurn.sideTurn
        } else if isCrawling {
            turnGoal = crawlDirection * 0.25
        } else {
            turnGoal = 0
        }
        turn += (turnGoal - turn) * min(1, dt * 5)

        // Skin rest outline.
        let breath = 1 + (isSleeping ? 0.04 * sin(clock * 1.1)
                          : 0.018 * sin(clock * 1.5))
        let swell = state.isRecording && !state.isPaused
            ? 1 + 0.05 * min(1, state.level * 1.6) : 1
        let lean = leanVector()
        let tall = mood.isYawning ? 1.0 : 0.0
        let bob = creep * 0.1 * sin(clock * 7)
        let rest = GooSkin.restPoints(
            center: center, radius: radius,
            squashY: state.squash, breath: breath,
            lean: lean, swell: swell, tall: tall,
            splatNormal: splatNormal, splatAmount: splatAmount,
            puddle: mood.isPuddle, bob: bob)
        skin!.step(dt: dt, rest: rest, radius: radius,
                   tremble: state.isThinking ? 26 : 0, clock: clock)

        // Strands: snap when pulled past their limits.
        let snapped = strands.step(dt: dt, clock: clock,
                                   lengths: state.strandLengths)
        for i in snapped {
            particles.stain(at: anchorPoint(i, edge: state.attachedEdge))
            particles.spray(at: anchorPoint(i, edge: state.attachedEdge),
                            count: 3, speed: 150,
                            along: PetPoint(x: -Double(state.strandDirection.width),
                                            y: -Double(state.strandDirection.height)),
                            randoms: randoms(3))
            skin?.kickAll(strength: 55, phase: Double.random(in: 0...6.28))
        }
        particles.step(dt: dt)
        stepArm(dt: dt)

        // Blink: irregular, lids sweeping (Tako: blink decays at 8/s).
        if clock > nextBlink, !isSleeping {
            blink = 1
            nextBlink = clock + Double.random(in: 2.4...6.5)
        }
        blink = max(0, blink - dt * 8)
        let lidGoal = blink > 0 ? abs(cos(blink * .pi))
            : (mood.isYawning ? 0.4 : 1)
        lid += (lidGoal - lid) * min(1, dt * 22)
        let heavyGoal = mood.heavyGoal(reaching: armOut > 6,
                                       reading: state.isWatching
                                           && state.isRecording)
        heavy += (heavyGoal - heavy) * min(1, dt * 12)

        // Sprout pop spring.
        let sproutTarget = state.hasSprout ? 1.0 : 0.0
        sproutPopV += ((sproutTarget - sproutPop) * 260 - sproutPopV * 15) * dt
        sproutPop += sproutPopV * dt

        if let start = grabStart,
           clock - start > PetCharGrab.totalDuration + 0.1 {
            grabStart = nil
            grabChars = []
            localPop = max(localPop, 0.35)   // absorbed: a gulp
        }
        // Gaze spring toward the look vector.
        let look = lookVector()
        gaze = petMix(gaze, look, min(1, dt * (mood.isDizzy ? 40 : 11)))
    }

    private func cursorNear(_ distance: Double) -> Bool {
        let o = state.cursorOffset
        return (o.width != 0 || o.height != 0)
            && Double(hypot(o.width, o.height)) < distance
    }

    private func perform(_ act: PetIdleAct) {
        switch act {
        case .hop:
            startHop(velocity: 210)
            skin?.kickAll(strength: 70, phase: Double.random(in: 0...6.28))
        case .peek:
            peekSide = Double(state.cursorOffset.width) > 0 ? -1 : 1
        case .highFive:
            highFiveTouched = false
        case .doodle:
            doodleShape = (doodleShape + 1) % 4
            doodleDone = false
        case .attachedKick:
            skin?.kickAll(strength: 55, phase: Double.random(in: 0...6.28))
        case .attachedPat:
            armPatUntil = clock + 1.1
            if let edge = state.attachedEdge {
                let dir = contentDirection(edge)
                let along = dir.normal
                armPatGoal = center + dir * (radius * 1.7)
                    + along * Double.random(in: -24...24)
            }
        case .yawnStretch, .glance, .smirk, .puddle,
             .attachedGlance, .attachedSmirk:
            break   // timers live in the mood machine
        }
    }

    /// Lean bulge toward the cursor; shy of leaning while grabbed,
    /// sleeping, recording (the swell speaks instead) or attached.
    private func leanVector() -> PetPoint {
        if isDragged || isSleeping || state.isWatching
            || state.isRecording || mood.isPuddle {
            leanCurrent = petMix(leanCurrent,
                                 PetPoint(x: state.isWhispering ? -0.16 : 0,
                                          y: 0),
                                 0.2)
            return leanCurrent
        }
        // PetLeanPolicy is continuous through the centre (no
        // sign-flip bulge); smoothing here absorbs the tick-rate
        // steps in cursorOffset so hover never shakes sideways.
        let target = PetLeanPolicy.vector(
            cursorOffset: PetPoint(
                x: Double(state.cursorOffset.width),
                y: Double(state.cursorOffset.height)),
            gazeOffset: PetPoint(
                x: Double(state.gazeOffset.width),
                y: Double(state.gazeOffset.height)))
        leanCurrent = petMix(leanCurrent, target, 0.18)
        return leanCurrent
    }

    private func lookVector() -> PetPoint {
        if mood.isDizzy {
            return PetPoint(x: cos(clock * 11), y: sin(clock * 11))
        }
        if mood.isGuilty {
            // Looks anywhere but at you.
            let away = PetPoint(x: -Double(state.cursorOffset.width),
                                y: -Double(state.cursorOffset.height))
            return (away.unit + PetPoint(x: 0, y: 0.5)).unit
        }
        if mood.isOops { return PetPoint(x: -0.8, y: -0.5) }
        if state.isThinking {
            return PetPoint(x: sin(clock * 2.4) * 0.7, y: 1)
        }
        if state.isWhispering { return PetPoint(x: -0.8, y: 0.2) }
        if let edge = state.previewEdge, isDragged {
            return contentDirection(edge)
        }
        if armOut > 6 {
            let to = armTip - center
            if to.length > 2 { return to.unit }
        }
        if state.isWatching && state.isRecording, let edge = state.attachedEdge {
            // Reading the window it holds, scanning a little.
            let dir = contentDirection(edge)
            return dir + dir.normal * (sin(clock * 2) * 0.4)
        }
        if mood.isLookingAside {
            if state.isWatching, let edge = state.attachedEdge {
                return contentDirection(edge)
            }
            return mood.lookDirection
        }
        if isDragged, hypot(state.velocity.width, state.velocity.height) > 90 {
            return PetPoint(x: -Double(state.velocity.width),
                            y: -Double(state.velocity.height)).unit
        }
        if isThrown {
            return PetPoint(x: Double(state.velocity.width),
                            y: Double(state.velocity.height)).unit
        }
        if let glance = PetHoverLook.look(
            hoverTime: hoverTime,
            cursorSide: Double(state.cursorOffset.width)) {
            // Close up it won't meet your eye for long: one
            // smooth glance aside and back (the old sign-of-sine
            // square wave snapped the eyes left/right ~3x/s).
            return glance
        }
        if isCrawling {
            return PetPoint(x: crawlDirection, y: 0.15)
        }
        return PetPoint(
            x: petClamp(Double(state.gazeOffset.width) / 3.4, -1, 1),
            y: petClamp(-Double(state.gazeOffset.height) / 2.6, -1, 1))
    }

    // MARK: - Reaching arm

    private func armRest() -> PetPoint {
        if state.isWatching, let edge = state.attachedEdge {
            return center + contentDirection(edge) * (radius * 0.55)
        }
        return legPoints(armLeg)[2]
    }

    private func armGoal() -> PetPoint? {
        if mood.isGuilty || isSleeping || mood.isPuddle { return nil }
        if let scene = mood.scene {
            switch scene {
            case .highFive:
                return center + PetPoint(x: mood.sceneSide * radius * 1.6,
                                         y: radius * 0.9)
            case .doodle:
                return doodlePoint()
            default:
                break
            }
        }
        if clock < armPatUntil, let goal = armPatGoal,
           state.activityLively, !state.isRecording { return goal }
        if state.isWatching, state.isRecording, let edge = state.attachedEdge {
            // Working the window: a limb in it, feeling about.
            let dir = contentDirection(edge)
            return center + dir * (radius * 1.9)
                + dir.normal * (sin(clock * 2.3) * 26
                                + cos(clock * 1.7) * 18)
        }
        if state.isWatching, state.isThinking, let edge = state.attachedEdge {
            let dir = contentDirection(edge)
            return center + dir * (radius * 1.6)
                + dir.normal * (sin(clock * 0.9) * 14)
        }
        // The cursor has gone quiet nearby: go for it (lively,
        // idle, not recording — the same gate as idle play).
        let o = PetPoint(x: Double(state.cursorOffset.width),
                         y: Double(state.cursorOffset.height))
        if state.activityLively, behaviourIsResting, !state.isRecording,
           !state.isMenuOpen, !state.isWatching, mood.scene == nil,
           cursorStillTime > 2.5, o.length > radius + 14, o.length < 260 {
            return center + o
        }
        return nil
    }

    private func stepArm(dt: Double) {
        var goal = armGoal()
        let rest = armRest()
        // Moved while the arm is out: caught. It was never doing
        // anything.
        if armOut > 12, cursorStillTime < 0.05, behaviourIsResting,
           !state.isWatching, mood.scene == nil, !mood.isGuilty {
            mood.caughtReaching()
            goal = nil
            armArrived = false
        }
        if let goal {
            if armOut < 2 {
                armLeg = goal.x >= center.x ? 3 : 0
            }
            let to = goal - armTip
            armTipV = armTipV + (to * 90 - armTipV * 13) * dt
            let quick = mood.scene != nil ? 170.0 : 62.0
            if armTipV.length > quick {
                armTipV = armTipV.unit * quick
            }
            if to.length <= 4, !armArrived {
                armArrived = true
                localPop = max(localPop, 0.5)
                if mood.scene == .highFive, !highFiveTouched {
                    // Wait for the cursor to meet it (checked below).
                }
            }
        } else {
            // Let go, it snaps home like elastic.
            let back = rest - armTip
            armTipV = armTipV + (back * 320 - armTipV * 15) * dt
            armArrived = false
        }
        armTip = armTip + armTipV * dt
        if goal == nil, (armTip - rest).length < 8, armTipV.length < 300 {
            armTip = rest
            armTipV = .zero
        }
        let wasOut = armOut
        armOut = (armTip - rest).length
        if goal == nil, wasOut > 10, armOut <= 10, armTipV.length > 120 {
            skin?.kickAll(strength: min(armTipV.length * 0.06, 70),
                          phase: Double.random(in: 0...6.28))
        }
        // Thinned while it moves fast, fills out when it stops.
        let thinGoal = 1 - petClamp(armTipV.length / 1100, 0, 0.32)
        armThickV += ((thinGoal - armThick) * 280 - armThickV * 8) * dt
        armThick = petClamp(armThick + armThickV * dt, 0.55, 1.35)

        // High-five: the cursor meets the raised limb.
        if mood.scene == .highFive, !highFiveTouched {
            let goalPoint = center + PetPoint(
                x: mood.sceneSide * radius * 1.6, y: radius * 0.9)
            let cursor = center + PetPoint(
                x: Double(state.cursorOffset.width),
                y: Double(state.cursorOffset.height))
            if cursorStillTime < 0.25,
               (cursor - goalPoint).length < radius * 0.65 {
                highFiveTouched = true
                mood.celebrate()
                localPop = max(localPop, 0.6)
                particles.spray(at: goalPoint, count: 7, speed: 110,
                                along: PetPoint(x: mood.sceneSide, y: 1),
                                randoms: randoms(7))
            }
        }
        if mood.scene == .doodle, !doodleDone,
           mood.clock > 0, doodleProgress() >= 1 {
            doodleDone = true
            if doodleShape % 2 == 0 { mood.celebrate() } else { mood.fumble() }
        }
    }

    // MARK: - Doodle scene

    private func doodleOrigin() -> PetPoint {
        center + PetPoint(x: mood.sceneSide * radius * 2.2, y: radius * 1.1)
    }

    private func doodlePoints() -> [PetPoint] {
        let r = radius, origin = doodleOrigin()
        let shape: [(Double, Double)]
        switch doodleShape {
        case 0: shape = [(-1, 0), (0, 0.7), (1, 0), (0, -0.7), (-1, 0),
                         (-1.4, 0.6), (-1, 0), (-1.4, -0.6)]
        case 1: shape = [(0, 1), (0.25, 0.25), (1, 0.2), (0.4, -0.2),
                         (0.65, -0.9), (0, -0.45), (-0.65, -0.9),
                         (-0.4, -0.2), (-1, 0.2), (-0.25, 0.25), (0, 1)]
        case 2: shape = [(-0.7, 0), (-0.5, 0.6), (0, 0.8), (0.6, 0.5),
                         (0.7, -0.2), (0, -0.7), (-0.7, 0), (-0.25, 0),
                         (0, -0.2), (0.3, 0)]
        default: shape = [(-0.8, 0), (-0.25, -0.65), (0.9, 0.8)]
        }
        return shape.map {
            origin + PetPoint(x: $0.0 * r * 0.88 * mood.sceneSide,
                              y: $0.1 * r * 0.88)
        }
    }

    private func doodleProgress() -> Double {
        // Scene runs 4.8s; drawing takes the first 2s. The mood
        // machine owns the deadline; progress derives from it.
        let remaining = mood.sceneUntil - mood.clock
        return petClamp((4.8 - remaining) / 2, 0, 1)
    }

    private func doodlePoint() -> PetPoint {
        let points = doodlePoints()
        guard points.count > 1 else { return center }
        let progress = doodleProgress() * Double(points.count - 1)
        let i = min(points.count - 2, Int(progress))
        return petMix(points[i], points[i + 1], progress - Double(i))
    }

    // MARK: - Drawing helpers

    private func pt(_ p: PetPoint) -> CGPoint { CGPoint(x: p.x, y: p.y) }

    private func ellipse(_ c: PetPoint, _ rx: Double, _ ry: Double) -> CGPath {
        CGPath(ellipseIn: CGRect(x: c.x - rx, y: c.y - ry,
                                 width: rx * 2, height: ry * 2), transform: nil)
    }

    private func smoothedSkin() -> [PetPoint] {
        var smooth = skin!.points
        let n = GooSkin.count
        for _ in 0..<2 {
            let before = smooth
            for i in 0..<n {
                smooth[i] = before[(i + n - 1) % n] * 0.25
                    + before[i] * 0.5
                    + before[(i + 1) % n] * 0.25
            }
        }
        return smooth
    }

    private func skinPath(_ pts: [PetPoint]) -> CGPath {
        let n = GooSkin.count
        let path = CGMutablePath()
        path.move(to: pt(pts[0]))
        for i in 0..<n {
            let p0 = pts[(i + n - 1) % n], p1 = pts[i]
            let p2 = pts[(i + 1) % n], p3 = pts[(i + 2) % n]
            path.addCurve(to: pt(p2),
                          control1: pt(p1 + (p2 - p0) * (1.0 / 6)),
                          control2: pt(p2 - (p3 - p1) * (1.0 / 6)))
        }
        path.closeSubpath()
        return path
    }

    /// Tapered limb through points, Catmull-Rom smoothed (Tako).
    private func taper(_ points: [PetPoint], _ w0: Double,
                       _ waist: Double, _ w1: Double,
                       into path: CGMutablePath) {
        var fine: [PetPoint] = []
        func at(_ i: Int) -> PetPoint {
            points[max(0, min(points.count - 1, i))]
        }
        for i in 0..<(points.count - 1) {
            let a = at(i - 1), b = at(i), c = at(i + 1), e = at(i + 2)
            for step in 0..<6 {
                let t = Double(step) / 6, t2 = t * t, t3 = t2 * t
                func f(_ a: Double, _ b: Double, _ c: Double, _ e: Double) -> Double {
                    0.5 * (2 * b + (c - a) * t
                           + (2 * a - 5 * b + 4 * c - e) * t2
                           + (3 * b - a - 3 * c + e) * t3)
                }
                fine.append(PetPoint(x: f(a.x, b.x, c.x, e.x),
                                     y: f(a.y, b.y, c.y, e.y)))
            }
        }
        fine.append(points[points.count - 1])
        var left: [CGPoint] = [], right: [CGPoint] = []
        for (i, p) in fine.enumerated() {
            let d = (fine[min(fine.count - 1, i + 1)]
                     - fine[max(0, i - 1)]).unit
            let s = Double(i) / Double(fine.count - 1)
            let w = s < 0.5 ? petMix(w0, waist, pow(s * 2, 0.55))
                : petMix(waist, w1, pow((s - 0.5) * 2, 1.8))
            let n = d.normal * w
            left.append(pt(p + n))
            right.append(pt(p - n))
        }
        path.addLines(between: left + right.reversed())
        path.closeSubpath()
    }

    // MARK: - Legs and arm

    private var hasLegs: Bool {
        !state.isWatching && !isSleeping && !mood.isPuddle
    }

    /// One of the four legs: hip, knee, foot, curled tip (Tako).
    private func legPoints(_ k: Int) -> [PetPoint] {
        let c = center, r = radius
        let f = Double(k) - 1.5
        let spread = r * 0.32
        let side: Double = f > 0 ? 1 : -1
        let hip = PetPoint(x: c.x + f * spread * 0.8, y: c.y - r * 0.62)
        if behaviourIsResting || isCrawling {
            let ground = groundY - 0.6 + hopOffset
            let phase = state.crawlPhase + Double(k) * .pi
            let step = creep
            let foot = PetPoint(
                x: c.x + f * spread * 1.5 + sin(phase) * 2.6 * step
                    + state.tentacleLagX * 0.2,
                y: ground + r * 0.1 + max(0, cos(phase)) * 2.4 * step)
            let knee = PetPoint(x: c.x + f * spread * 1.05,
                                y: (hip.y + ground) / 2)
            return [hip, knee, foot,
                    foot + PetPoint(x: side * r * 0.2, y: -r * 0.02),
                    foot + PetPoint(x: side * r * 0.32, y: r * 0.1)]
        }
        // Off the ground they hang and wiggle; at speed they
        // stream out behind it.
        let wiggle = sin(clock * 9 + Double(k) * 1.7) * r * 0.14
        let hang = PetPoint(x: f * r * 0.22 + wiggle
                                + state.tentacleLagX * 0.35,
                            y: -r * 0.62)
        let velocity = PetPoint(x: Double(state.velocity.width),
                                y: Double(state.velocity.height))
        let speed = velocity.length
        let streaming = petClamp((speed - 260) / 500, 0, 1)
        let behind = (velocity * -1).unit
        let across = behind.normal * (f * r * 0.34)
        let foot = hip + petMix(hang, behind * (r * 1.25) + across, streaming)
        let knee = petMix(hip, foot, 0.5) + PetPoint(x: f * r * 0.08, y: 0)
        let curl = petMix(PetPoint(x: side * r * 0.16, y: r * 0.1),
                          behind.normal * (side * r * 0.2), streaming)
        return [hip, knee, foot, foot + curl]
    }

    private func legsPath() -> CGPath {
        guard hasLegs else { return CGMutablePath() }
        let c = center, r = radius
        let out = armOut > 3 && !state.isWatching
        // The web between the legs where they leave the body, so
        // no chink of background shows between two of them.
        var joined: CGPath = ellipse(
            PetPoint(x: c.x, y: c.y - r * 0.88), r * 0.5, r * 0.32)
        // Bridges where legs nearly meet, so the goo never closes
        // round a pinhole of background between them.
        let touching = r * 0.28 + 5.2
        let legs = (0..<4).filter { !(out && $0 == armLeg) }
            .map { legPoints($0) }
        for a in 0..<legs.count {
            for b in (a + 1)..<legs.count {
                for joint in [1, 2]
                where (legs[a][joint] - legs[b][joint]).length < touching {
                    let bridge = CGMutablePath()
                    bridge.move(to: pt(legs[a][joint]))
                    bridge.addLine(to: pt(legs[b][joint]))
                    joined = joined.union(bridge.copy(
                        strokingWithWidth: r * 0.24, lineCap: .round,
                        lineJoin: .round, miterLimit: 1))
                }
            }
        }
        for (a, b) in [(0, 1), (2, 3)] where !(out && (a == armLeg || b == armLeg)) {
            let p = legPoints(a), q = legPoints(b)
            joined = joined.union(ellipse(
                (p[1] + q[1] + p[2] + q[2]) * 0.25, r * 0.17, r * 0.2))
        }
        for k in 0..<4 where !(out && k == armLeg) {
            let limb = CGMutablePath()
            taper(legPoints(k), r * 0.22, max(1.7, r * 0.11),
                  max(1.5, r * 0.085), into: limb)
            joined = joined.union(limb)
        }
        return joined
    }

    /// The reaching limb: one soft curve root to tip with a ripple
    /// running its length, thinning as it lengthens, round pad.
    private func armPath() -> CGPath? {
        guard armOut > 3 else { return nil }
        let r = radius
        let isLeg = !state.isWatching
        let root = isLeg ? legPoints(armLeg)[0]
            : center + (armTip - center).unit * (r * 0.55)
        let side: Double = armTip.x >= root.x ? 1 : -1
        let reachOut = petClamp(armOut * 0.5, 0, r * 1.5)
        let elbow = isLeg
            ? PetPoint(x: root.x + side * reachOut,
                       y: root.y - petClamp(reachOut * 0.45, 0, r * 0.5))
            : root
        let chord = armTip - root
        let n = chord.unit.normal
        let sag = isLeg ? 0
            : petClamp(armOut * 0.3, 0, 32) * (n.y >= 0 ? -1 : 1)
        let bend = isLeg
            ? elbow + (elbow - petMix(root, armTip, 0.5)) * 0.6
            : petMix(root, armTip, 0.5) + n * (sag * 2)
        var points: [PetPoint] = []
        let steps = 9
        for i in 0...steps {
            let s = Double(i) / Double(steps)
            let base = root * ((1 - s) * (1 - s))
                + bend * (2 * s * (1 - s)) + armTip * (s * s)
            let tangent = ((bend - root) * (2 * (1 - s))
                           + (armTip - bend) * (2 * s)).unit
            let wave = sin(s * 6 - clock * 5)
                * min(isLeg ? 5 : 3, armOut * 0.08) * sin(s * .pi)
            var p = base + tangent.normal * wave
            if armArrived, i == steps {
                p = p + PetPoint(x: 0, y: sin(clock * 14) * 2)  // tap tap
            }
            points.append(p)
        }
        let slim = petClamp((r * 1.6 / max(r * 1.6, armOut)).squareRoot(),
                            0.6, 1) * armThick
        let limb = CGMutablePath()
        if isLeg {
            taper(points, r * 0.24, max(1.7, r * 0.13 * slim),
                  max(1.5, r * 0.1 * slim), into: limb)
            limb.addPath(ellipse(points[points.count - 1],
                                 max(1.6, r * 0.13 * armThick),
                                 max(1.6, r * 0.13 * armThick)))
        } else {
            taper(points, r * 0.36, max(2, r * 0.17 * slim),
                  max(1.6, r * 0.12 * slim), into: limb)
            limb.addPath(ellipse(points[points.count - 1],
                                 r * 0.19 * armThick, r * 0.19 * armThick))
        }
        return limb
    }

    // MARK: - Strands

    /// Anchor on the window edge line: body-hug placement
    /// (AttachGeometry) puts the edge exactly anchorOffset
    /// inside the sprite, so strand feet land on the glass
    /// with the body hugGap away — same on all four edges.
    private func anchorPoint(_ i: Int, edge: AttachEdge?) -> PetPoint {
        let c = center, r = radius
        let offset = [-0.42, 0, 0.42][i] * r
            + sin(clock * 0.8 + Double(i) * 2) * 1.2
        let side = state.isWatching
            ? state.attachedSide : state.previewSide
        let e = edge ?? .left
        let anchor: Double
        if state.isWatching {
            // Attached: feet exactly on the edge line.
            anchor = AttachGeometry.anchorOffset(
                edge: e, side: side,
                spriteSize: PetSize(width: Double(bounds.width),
                                    height: Double(bounds.height)))
        } else {
            // Preview: feelers reach past the body toward the
            // candidate edge, further the closer it is. (Using
            // the attached hug anchor here shrank them to 2pt
            // and the magnet disappeared.)
            let centre = (e == .left || e == .right) ? c.x : c.y
            let limit = (e == .left || e == .right)
                ? Double(bounds.width) : Double(bounds.height)
            anchor = petClamp(
                centre + AttachGeometry.feelerDirection(
                    edge: e, side: side)
                    * (r + AttachGeometry.feelerReach(
                        strength: state.previewStrength)),
                2, limit - 2)
        }
        switch e {
        case .left, .right:
            return PetPoint(x: anchor, y: c.y + offset)
        case .top, .bottom:
            return PetPoint(x: c.x + offset, y: anchor)
        }
    }

    private func strandPath(_ i: Int) -> CGPath? {
        guard strands.reach[i] > 0.02 else { return nil }
        // The middle strand becomes the arm while it is reaching
        // into the window it holds.
        if state.isWatching, i == 1, armOut > 3 { return nil }
        let r = radius
        let edge = state.attachedEdge ?? state.previewEdge
        var anchor = anchorPoint(i, edge: edge)
        if !state.strandLengths.isEmpty, i < state.strandLengths.count {
            // Being pulled off: anchors stay on the glass while
            // the body moves away, so the strand stretches thin.
            let dir = PetPoint(x: Double(state.strandDirection.width),
                               y: Double(state.strandDirection.height)).unit
            let along = dir.normal * ([-0.42, 0, 0.42][i] * r)
            anchor = center + dir * state.strandLengths[i] + along
            anchor.x = petClamp(anchor.x, 2, Double(bounds.width) - 2)
            anchor.y = petClamp(anchor.y, 2, Double(bounds.height) - 2)
        }
        let d = (anchor - center).unit
        let n = d.normal
        let base = center + d * (r * 0.55)
        let tip = petMix(base, anchor, strands.reach[i])
        let length = (tip - base).length
        // Stretching thins it, like anything with a fixed amount
        // of goo in it.
        let neck = petClamp(r * 0.32 * (22 / max(22, length)), 1.7, r * 0.32)
        let gripped = strands.stuck[i] ? strands.reach[i]
            : strands.reach[i] * 0.3
        let foot = (i == 1 ? r * 0.34 : r * 0.24) * gripped + neck * 0.5
        let root = r * (i == 1 ? 0.55 : 0.42)
        // A gripping foot lies flat along the window edge.
        let edgeDir = edgeDirection(edge, side: state.isWatching ? state.attachedSide : state.previewSide)
        let alongEdge = edgeDir.normal
        let flat = petMix(n, alongEdge, gripped).unit
        let sag = PetPoint(x: 0,
                           y: -(1.5 + sin(clock * 1.3 + Double(i)))
                               * min(1, length / 40))
        let mid = petMix(base, tip, 0.5) + sag
        let back = d * -1
        let flare = neck + (foot - neck) * 0.12
        let reachBack = max(2, length * 0.3)
        let path = CGMutablePath()
        path.move(to: pt(tip + flat * foot))
        path.addCurve(to: pt(mid + n * neck),
                      control1: pt(tip + back * reachBack + flat * flare),
                      control2: pt(mid + d * (length * 0.14) + n * neck))
        path.addCurve(to: pt(base + n * root),
                      control1: pt(mid + back * (length * 0.14) + n * neck),
                      control2: pt(base + d * (length * 0.2) + n * root))
        path.addLine(to: pt(base - n * root))
        path.addCurve(to: pt(mid - n * neck),
                      control1: pt(base + d * (length * 0.2) - n * root),
                      control2: pt(mid + back * (length * 0.14) - n * neck))
        path.addCurve(to: pt(tip - flat * foot),
                      control1: pt(mid + d * (length * 0.14) - n * neck),
                      control2: pt(tip + back * reachBack - flat * flare))
        path.closeSubpath()
        return path
    }

    // MARK: - Drawing

    private func draw() {
        guard skin != nil, bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let pts = smoothedSkin()
        let body = skinPath(pts)
        bodyLayer.path = body
        let legs = legsPath()
        legsLayer.path = legs
        let arm = armPath()
        armsLayer.path = arm
        var strandPaths: [CGPath] = []
        for i in 0..<3 {
            let path = strandPath(i)
            strandLayers[i].path = path
            if let path { strandPaths.append(path) }
        }

        // Filtered layers cover only their content (blur cost bound).
        var box = CGRect(x: center.x - radius * 2.6,
                         y: center.y - radius * 2.6,
                         width: radius * 5.2, height: radius * 5.2)
        for path in strandPaths + [arm].compactMap({ $0 }) {
            box = box.union(path.boundingBoxOfPath)
        }
        box = box.insetBy(dx: -18, dy: -18)
        for layer in [liquid, cyanLiquid] where layer.bounds != box {
            layer.bounds = box
            layer.position = CGPoint(x: box.midX, y: box.midY)
        }
        fitShade(body: body, limbs: [legs, arm].compactMap { $0 }
                    + strandPaths)

        // Ground shadow only while standing on something.
        if behaviourIsResting || isCrawling || isSleeping {
            let w = radius * 1.2
            ground.shadowRadius = max(1.6, radius * 0.16)
            ground.shadowPath = CGPath(
                ellipseIn: CGRect(x: center.x - w, y: groundY - 1.5,
                                  width: w * 2, height: 3), transform: nil)
        } else {
            ground.shadowPath = nil
        }

        gloss.path = highlight(pts)
        rim.path = rimLight(pts)
        drawHeadphone()
        drawOutfit()
        drawCharGrab()
        drawFace()
        drawBitsAndScenes()
        drawSproutAndBadge()
    }

    /// One light over body and every limb together.
    private func fitShade(body: CGPath, limbs: [CGPath]) {
        let own = body.boundingBoxOfPath
        var box = own
        for limb in limbs where !limb.isEmpty {
            box = box.union(limb.boundingBoxOfPath)
        }
        box = box.insetBy(dx: -1, dy: -1)
        guard box.width > 1, box.height > 1 else { return }
        shade.frame = box
        let light = CGPoint(
            x: (own.minX + own.width * 0.34 - box.minX) / box.width,
            y: (own.minY + own.height * 0.72 - box.minY) / box.height)
        shade.startPoint = light
        shade.endPoint = CGPoint(
            x: light.x + own.width * 0.78 / box.width,
            y: light.y + own.height * 0.78 / box.height)
        var home = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        shadeMask.frame = CGRect(origin: .zero, size: box.size)
        shadeBody.path = body.copy(using: &home)
        var limbsUnion: CGPath?
        for limb in limbs where !limb.isEmpty {
            limbsUnion = limbsUnion?.union(limb) ?? limb
        }
        shadeLimbs.path = limbsUnion?.copy(using: &home)
    }

    /// Wet crescent just inside the upper-left skin, swelling in
    /// the middle and fading to points, following the actual skin.
    private func highlight(_ pts: [PetPoint]) -> CGPath {
        arcBand(pts, from: 0.58, to: 0.92, thick: 0.11)
    }

    /// Faint cyan bounce low on the right.
    private func rimLight(_ pts: [PetPoint]) -> CGPath {
        arcBand(pts, from: -0.08, to: 0.18, thick: 0.05)
    }

    private func arcBand(_ pts: [PetPoint], from a: Double, to b: Double,
                         thick: Double) -> CGPath {
        let n = Double(GooSkin.count)
        func at(_ f: Double, _ inset: Double) -> PetPoint {
            let x = (f * n).truncatingRemainder(dividingBy: n)
            let i = Int(x < 0 ? x + n : x)
            let t = (x < 0 ? x + n : x) - Double(i)
            let p = petMix(pts[i % GooSkin.count],
                           pts[(i + 1) % GooSkin.count], t)
            return petMix(center, p, inset)
        }
        let path = CGMutablePath()
        let steps = 14
        var outer: [CGPoint] = [], inner: [CGPoint] = []
        for k in 0...steps {
            let s = Double(k) / Double(steps)
            let f = petMix(a, b, s) * 0.5   // fraction of the ring
            outer.append(pt(at(f, 0.86)))
            inner.append(pt(at(f, 0.86 - thick * sin(s * .pi))))
        }
        path.addLines(between: outer + inner.reversed())
        path.closeSubpath()
        return path
    }

    private func drawHeadphone() {
        let c = center, r = radius
        let squashY = state.squash * (mood.isPuddle ? 0.55 : 1)
        let tall = mood.isYawning ? 1.0 : 0.0
        // Band: thick arc over the dome, fused into the cyan goo,
        // turning and squashing with the head.
        let bandCenter = PetPoint(x: c.x + turn * r * 0.35,
                                  y: c.y - (1 - squashY) * r * 0.5)
        let band = CGMutablePath()
        band.addArc(center: pt(bandCenter),
                    radius: r * 1.04 * (0.72 + 0.28 * squashY)
                        * (1 + tall * 0.1),
                    startAngle: .pi * 0.08, endAngle: .pi * 0.92,
                    clockwise: false)
        bandLayer.path = band
        bandLayer.lineWidth = r * 0.20
        // Ear cups: goo blobs on the sides of the head, the far
        // one narrowing as the head turns side-on.
        let cupY = c.y + r * 0.10 * squashY
        let squeezeL = PetFaceTurn.turned(x: -0.95, y: 0, turn: turn).squeeze
        let squeezeR = PetFaceTurn.turned(x: 0.95, y: 0, turn: turn).squeeze
        cupL.path = ellipse(PetPoint(x: c.x - r * 1.02 + turn * r * 0.3,
                                     y: cupY),
                            r * 0.24 * squeezeL, r * 0.34)
        cupR.path = ellipse(PetPoint(x: c.x + r * 1.02 + turn * r * 0.3,
                                     y: cupY),
                            r * 0.24 * squeezeR, r * 0.34)
        // Glow = state: recording pulses with the voice, whisper
        // steady-bright, watching soft, thinking breathing, idle faint.
        let glow: Double
        if state.isRecording && !state.isPaused {
            glow = 5 + 9 * min(1, state.level * 1.6)
        } else if state.isWhispering {
            glow = 10
        } else if state.isThinking {
            glow = 6 + 3 * sin(clock * 4)
        } else if state.isWatching {
            glow = 6
        } else {
            glow = 2.5
        }
        cyanLiquid.shadowRadius = glow
        cyanLiquid.shadowOpacity = (state.isRecording && !state.isPaused)
            || state.isWhispering ? 0.95 : 0.55
    }

    /// Wardrobe following the skin (Tako outfits, Resona's
    /// drawing): every piece rides the dome/body centre, so
    /// squash, breath, lean and the attached side-turn carry
    /// it; puddle/sleep flatten and tilt it. Corgi: orange
    /// hood + upright ears with pink inners and a cream blaze.
    /// Santa: velvet cone + brim + pom + gold bell, green
    /// scarf with a hanging tail, fairy lights twinkling on
    /// brim and scarf. Whale girl: black forked tail wagging
    /// behind the goo, white lace apron with a little blue
    /// whale, and a spout when pleased.
    private func drawOutfit() {
        for layer in [outfitBack, earL, earR, earInnerL,
                      earInnerR, hood, hatCone, hatBrim, hatPom,
                      bell, scarf, scarfTail, scarfStripe, apron,
                      apronMark, spout] + lightLayers {
            layer.path = nil
        }
        guard let outfit = state.outfit else { return }
        let c = center, r = radius
        let squashY = state.squash * (mood.isPuddle ? 0.55 : 1)
        let tilt = PetOutfitPolicy.tilt(turn: turn,
                                        leanX: leanCurrent.x,
                                        sleeping: isSleeping)
        let squeeze = petClamp(cos(turn), 0.72, 1)
        let baseX = c.x + turn * r * 0.30
        let domeY = c.y + r * 0.78 * squashY
        func color(_ red: Double, _ green: Double,
                   _ blue: Double, _ alpha: Double = 1) -> CGColor {
            NSColor(srgbRed: red, green: green, blue: blue,
                    alpha: alpha).cgColor
        }
        switch outfit {
        case .corgi:
            let orange = color(0.91, 0.60, 0.29)
            let pink = color(0.99, 0.76, 0.72)
            let cream = color(1, 0.97, 0.91)
            // Hood cap over the dome.
            let hw = r * 0.88 * squeeze
            let cap = CGMutablePath()
            cap.move(to: pt(PetPoint(x: baseX - hw, y: domeY - 2)))
            cap.addQuadCurve(
                to: pt(PetPoint(x: baseX + hw, y: domeY - 2)),
                control: pt(PetPoint(
                    x: baseX + sin(tilt) * r * 0.3,
                    y: domeY + r * 0.72 * squashY)))
            cap.addQuadCurve(
                to: pt(PetPoint(x: baseX - hw, y: domeY - 2)),
                control: pt(PetPoint(x: baseX,
                                     y: domeY + r * 0.10)))
            cap.closeSubpath()
            hood.fillColor = orange
            hood.path = cap
            // Upright ears; the far one narrows with the turn.
            for (side, ear, inner) in
                [(-1.0, earL, earInnerL), (1.0, earR, earInnerR)] {
                let earSqueeze = PetFaceTurn.turned(
                    x: side * 0.62, y: 0, turn: turn).squeeze
                let rootX = baseX + side * r * 0.60 * squeeze
                let rootY = domeY + r * 0.30 * squashY
                let w = r * 0.30 * earSqueeze
                let h = r * 0.88 * (0.8 + 0.2 * squashY)
                let lean = sin(tilt) * h * 0.5 + side * r * 0.06
                let tip = PetPoint(x: rootX + lean, y: rootY + h)
                let path = CGMutablePath()
                path.move(to: pt(PetPoint(x: rootX - w, y: rootY)))
                path.addQuadCurve(
                    to: pt(tip),
                    control: pt(PetPoint(x: rootX - w * 0.9,
                                         y: rootY + h * 0.62)))
                path.addQuadCurve(
                    to: pt(PetPoint(x: rootX + w, y: rootY)),
                    control: pt(PetPoint(x: rootX + w * 0.9,
                                         y: rootY + h * 0.62)))
                path.closeSubpath()
                ear.fillColor = orange
                ear.path = path
                let innerPath = CGMutablePath()
                innerPath.move(to: pt(PetPoint(
                    x: rootX - w * 0.45, y: rootY + h * 0.10)))
                innerPath.addQuadCurve(
                    to: pt(PetPoint(x: rootX + lean * 0.8,
                                    y: rootY + h * 0.78)),
                    control: pt(PetPoint(x: rootX - w * 0.4,
                                         y: rootY + h * 0.5)))
                innerPath.addQuadCurve(
                    to: pt(PetPoint(x: rootX + w * 0.45,
                                    y: rootY + h * 0.10)),
                    control: pt(PetPoint(x: rootX + w * 0.4,
                                         y: rootY + h * 0.5)))
                innerPath.closeSubpath()
                inner.fillColor = pink
                inner.path = innerPath
            }
            // Cream blaze down the forehead.
            let blaze = CGMutablePath()
            blaze.move(to: pt(PetPoint(x: baseX,
                                       y: domeY + r * 0.52)))
            blaze.addQuadCurve(
                to: pt(PetPoint(x: baseX - r * 0.16 * squeeze,
                                y: domeY - r * 0.04)),
                control: pt(PetPoint(x: baseX - r * 0.10 * squeeze,
                                     y: domeY + r * 0.24)))
            blaze.addQuadCurve(
                to: pt(PetPoint(x: baseX, y: domeY + r * 0.52)),
                control: pt(PetPoint(x: baseX + r * 0.10 * squeeze,
                                     y: domeY + r * 0.24)))
            blaze.closeSubpath()
            bell.fillColor = cream
            bell.path = blaze
        case .santa:
            let halfWidth = r * 0.78 * squeeze
            let height = r * 1.05 * (0.75 + 0.25 * squashY)
            let tip = PetPoint(
                x: baseX + sin(tilt) * height - r * 0.42 * squeeze,
                y: domeY + cos(tilt) * height * 0.82)
            let cone = CGMutablePath()
            cone.move(to: pt(PetPoint(x: baseX - halfWidth,
                                      y: domeY)))
            cone.addQuadCurve(
                to: pt(tip),
                control: pt(PetPoint(
                    x: baseX - halfWidth * 0.55
                        + sin(tilt) * height * 0.4,
                    y: domeY + height * 0.72)))
            cone.addQuadCurve(
                to: pt(PetPoint(x: baseX + halfWidth, y: domeY)),
                control: pt(PetPoint(
                    x: baseX + halfWidth * 0.35
                        + sin(tilt) * height * 0.5,
                    y: domeY + height * 0.55)))
            cone.closeSubpath()
            hatCone.fillColor = color(0.84, 0.12, 0.14)
            hatCone.path = cone
            let brimCenter = PetPoint(x: baseX, y: domeY + r * 0.04)
            hatBrim.fillColor = color(1, 0.99, 0.97)
            hatBrim.path = ellipse(brimCenter, halfWidth * 1.08,
                                   r * 0.20)
            hatBrim.setAffineTransform(CGAffineTransform(
                translationX: brimCenter.x, y: brimCenter.y)
                .rotated(by: -tilt * 0.6)
                .translatedBy(x: -brimCenter.x, y: -brimCenter.y))
            hatPom.fillColor = color(1, 0.99, 0.97)
            hatPom.path = ellipse(tip, r * 0.21, r * 0.21)
            // Gold bell beside the pom, swinging with the tilt.
            let bellCenter = tip + PetPoint(
                x: r * 0.20 * squeeze + sin(clock * 3.1) * 1.2,
                y: -r * 0.16)
            bell.fillColor = color(0.95, 0.72, 0.20)
            bell.path = ellipse(bellCenter, r * 0.13, r * 0.13)
            // Knitted scarf: band at the neck, tail hanging on
            // the side away from the lean, cream stripe+fringe.
            let green = color(0.10, 0.45, 0.25)
            let neckY = c.y - r * 0.74 * squashY
            let bandW = r * 0.82 * squeeze
            scarf.fillColor = green
            scarf.path = ellipse(PetPoint(x: baseX, y: neckY),
                                 bandW, r * 0.18)
            let tailSide: Double = leanCurrent.x >= 0 ? -1 : 1
            let tailX = baseX + tailSide * bandW * 0.72
            let sway = sin(clock * 2.2) * 1.6
                - leanCurrent.x * r * 0.3
            let tailTop = neckY - r * 0.08
            let tailBottom = tailTop - r * 0.85 * squashY
            let tailPath = CGMutablePath()
            tailPath.move(to: pt(PetPoint(x: tailX - r * 0.17,
                                          y: tailTop)))
            tailPath.addLine(to: pt(PetPoint(x: tailX + r * 0.17,
                                             y: tailTop)))
            tailPath.addQuadCurve(
                to: pt(PetPoint(x: tailX + r * 0.15 + sway,
                                y: tailBottom)),
                control: pt(PetPoint(x: tailX + r * 0.19,
                                     y: (tailTop + tailBottom) / 2)))
            tailPath.addLine(to: pt(PetPoint(
                x: tailX - r * 0.15 + sway, y: tailBottom)))
            tailPath.addQuadCurve(
                to: pt(PetPoint(x: tailX - r * 0.17, y: tailTop)),
                control: pt(PetPoint(x: tailX - r * 0.19,
                                     y: (tailTop + tailBottom) / 2)))
            tailPath.closeSubpath()
            scarfTail.fillColor = green
            scarfTail.path = tailPath
            let stripe = CGMutablePath()
            let stripeY = tailBottom + r * 0.22
            stripe.addRect(CGRect(
                x: tailX - r * 0.16 + sway * 0.8, y: stripeY,
                width: r * 0.32, height: r * 0.10))
            for k in 0..<3 {
                let fx = tailX + sway + (Double(k) - 1) * r * 0.11
                stripe.addRect(CGRect(
                    x: fx - r * 0.035, y: tailBottom - r * 0.12,
                    width: r * 0.07, height: r * 0.12))
            }
            scarfStripe.fillColor = color(1, 0.96, 0.86)
            scarfStripe.path = stripe
            // Fairy lights nestled in brim and scarf, twinkling
            // in four colour groups (still when sleeping).
            let bulbColors = [color(1, 0.35, 0.30),
                              color(1, 0.80, 0.30),
                              color(0.35, 0.95, 0.55),
                              color(0.35, 0.85, 1)]
            let bulbPaths = (0..<4).map { _ in CGMutablePath() }
            var bulbIndex = 0
            func bulb(_ p: PetPoint) {
                bulbPaths[bulbIndex % 4].addPath(
                    ellipse(p, 2.3, 2.3))
                bulbIndex += 1
            }
            for k in 0..<7 {
                let f = Double(k) / 6 - 0.5
                bulb(PetPoint(
                    x: brimCenter.x + f * halfWidth * 2,
                    y: brimCenter.y - abs(f) * r * 0.10
                        + sin(f * .pi) * r * 0.06))
            }
            for k in 0..<5 {
                let f = Double(k) / 4 - 0.5
                bulb(PetPoint(x: baseX + f * bandW * 1.7,
                              y: neckY + sin(f * .pi) * r * 0.05))
            }
            for (index, layer) in lightLayers.enumerated() {
                layer.fillColor = bulbColors[index]
                layer.path = bulbPaths[index]
                layer.opacity = isSleeping ? 0.35
                    : Float(0.6 + 0.4 * sin(
                        clock * 6 + Double(index) * 1.7))
            }
        case .whale:
            // Forked black tail behind the goo, wagging; it
            // grows opposite the face turn.
            let side: Double = turn > 0.08 ? -1 : 1
            let wag = sin(clock * 3.2) * r * 0.16
            let rootTop = PetPoint(x: c.x + side * r * 0.55,
                                   y: c.y - r * 0.30 * squashY)
            let rootBottom = PetPoint(x: c.x + side * r * 0.62,
                                      y: c.y - r * 0.85 * squashY)
            let stem = PetPoint(x: c.x + side * r * 1.25,
                                y: c.y - r * 0.55 * squashY + wag)
            let flukeTop = PetPoint(x: c.x + side * r * 1.85,
                                    y: stem.y + r * 0.62)
            let notch = PetPoint(x: c.x + side * r * 1.55,
                                 y: stem.y)
            let flukeBottom = PetPoint(x: c.x + side * r * 1.85,
                                       y: stem.y - r * 0.62)
            let tail = CGMutablePath()
            tail.move(to: pt(rootTop))
            tail.addQuadCurve(to: pt(flukeTop),
                              control: pt(stem + PetPoint(
                                  x: 0, y: r * 0.30)))
            tail.addQuadCurve(to: pt(notch),
                              control: pt(PetPoint(
                                  x: stem.x + side * r * 0.42,
                                  y: stem.y + r * 0.18)))
            tail.addQuadCurve(to: pt(flukeBottom),
                              control: pt(PetPoint(
                                  x: stem.x + side * r * 0.42,
                                  y: stem.y - r * 0.18)))
            tail.addQuadCurve(to: pt(rootBottom),
                              control: pt(stem + PetPoint(
                                  x: 0, y: -r * 0.30)))
            tail.closeSubpath()
            outfitBack.fillColor = color(0.055, 0.055, 0.09)
            outfitBack.path = tail
            // White lace apron on the front, low enough to
            // leave the mouth clear, little blue whale on it.
            let apronCenter = PetPoint(x: baseX,
                                       y: c.y - r * 0.82 * squashY)
            let apronW = r * 0.58 * squeeze
            let apronH = r * 0.32 * squashY
            let bib = CGMutablePath()
            bib.addPath(ellipse(apronCenter, apronW, apronH))
            for k in 0..<7 {
                let f = Double(k) / 6 - 0.5
                bib.addPath(ellipse(
                    PetPoint(x: apronCenter.x + f * apronW * 1.8,
                             y: apronCenter.y - apronH
                                 + abs(f) * apronH * 0.5),
                    r * 0.09, r * 0.09))
            }
            apron.fillColor = color(1, 1, 1, 0.96)
            apron.path = bib
            let mark = CGMutablePath()
            mark.addPath(ellipse(apronCenter, r * 0.22 * squeeze,
                                 r * 0.15))
            mark.move(to: pt(apronCenter + PetPoint(
                x: r * 0.20 * squeeze, y: 0)))
            mark.addLine(to: pt(apronCenter + PetPoint(
                x: r * 0.38 * squeeze, y: r * 0.16)))
            mark.addLine(to: pt(apronCenter + PetPoint(
                x: r * 0.38 * squeeze, y: -r * 0.16)))
            mark.closeSubpath()
            apronMark.fillColor = color(0.25, 0.55, 0.95)
            apronMark.path = mark
            // Spout when pleased: three droplets arcing up.
            let amount = max(localPop,
                             mood.isHappy ? 0.8 : 0)
            if amount > 0.05 && !isSleeping {
                let drops = CGMutablePath()
                for (dx, dy, size) in
                    [(-0.34, 0.55, 0.10), (0.0, 0.85, 0.13),
                     (0.34, 0.55, 0.10)] as
                    [(Double, Double, Double)] {
                    drops.addPath(ellipse(
                        PetPoint(x: baseX + dx * r * squeeze,
                                 y: domeY + dy * r * amount),
                        r * size, r * size * 1.35))
                }
                spout.fillColor = color(0.45, 0.85, 1, 0.85)
                spout.path = drops
            }
        default:
            drawFestivalOutfit(outfit, baseX: baseX, domeY: domeY,
                               squeeze: squeeze, squashY: squashY,
                               tilt: tilt)
        }
    }

    /// Festival outfits: one goo-fused cap riding the dome
    /// (squash/tilt/turn carry it like corgi/Santa) plus a
    /// motif per festival — lanterns, heart, flower crown,
    /// willow, pinwheel, zongzi, stars, rabbit ears + moon,
    /// pumpkin, feather, cake candles. Palette + motif only;
    /// geometry is shared so every piece deforms together.
    private func drawFestivalOutfit(
        _ outfit: PetOutfit, baseX: Double, domeY: Double,
        squeeze: Double, squashY: Double, tilt: Double) {
        let r = radius, c = center
        func color(_ red: Double, _ green: Double,
                   _ blue: Double, _ alpha: Double = 1) -> CGColor {
            NSColor(srgbRed: red, green: green, blue: blue,
                    alpha: alpha).cgColor
        }
        // (cap, accent, motif)
        let spec: (CGColor, CGColor, String)
        switch outfit {
        case .springFestival:
            spec = (color(0.82, 0.10, 0.12), color(0.98, 0.78, 0.25), "fu")
        case .lantern:
            spec = (color(0.85, 0.16, 0.14), color(1, 0.82, 0.35), "lanterns")
        case .valentine:
            spec = (color(0.96, 0.45, 0.62), color(0.85, 0.12, 0.30), "heart")
        case .flower:
            spec = (color(0.55, 0.80, 0.45), color(0.98, 0.55, 0.75), "flowers")
        case .qingming:
            spec = (color(0.35, 0.68, 0.38), color(0.75, 0.92, 0.55), "willow")
        case .labour:
            spec = (color(0.95, 0.55, 0.15), color(0.25, 0.35, 0.65), "star")
        case .children:
            spec = (color(0.30, 0.70, 0.95), color(1, 0.80, 0.25), "pinwheel")
        case .dragonBoat:
            spec = (color(0.20, 0.62, 0.32), color(0.92, 0.85, 0.60), "zongzi")
        case .qixi:
            spec = (color(0.42, 0.30, 0.78), color(1, 0.85, 0.40), "stars")
        case .midAutumn:
            spec = (color(0.25, 0.32, 0.72), color(1, 0.88, 0.55), "rabbitMoon")
        case .nationalDay:
            spec = (color(0.85, 0.12, 0.14), color(1, 0.82, 0.25), "star")
        case .halloween:
            spec = (color(0.95, 0.52, 0.12), color(0.30, 0.55, 0.25), "pumpkin")
        case .thanksgiving:
            spec = (color(0.55, 0.36, 0.20), color(0.90, 0.55, 0.25), "feather")
        case .birthday:
            spec = (color(0.55, 0.40, 0.95), color(1, 0.75, 0.85), "cake")
        default:
            spec = (color(0.5, 0.5, 0.5), color(1, 1, 1), "star")
        }
        let (capColor, accent, motif) = spec
        let hw = r * 0.84 * squeeze
        let sway = sin(clock * 2.4) * (isSleeping ? 0.4 : 1.2)
        // Cap dome fused over the head, leaning with tilt.
        let cap = CGMutablePath()
        cap.move(to: pt(PetPoint(x: baseX - hw, y: domeY - 2)))
        cap.addQuadCurve(
            to: pt(PetPoint(x: baseX + hw, y: domeY - 2)),
            control: pt(PetPoint(
                x: baseX + sin(tilt) * r * 0.45,
                y: domeY + r * 0.95 * squashY)))
        cap.addQuadCurve(
            to: pt(PetPoint(x: baseX - hw, y: domeY - 2)),
            control: pt(PetPoint(x: baseX, y: domeY + r * 0.08)))
        cap.closeSubpath()
        hood.fillColor = capColor
        hood.path = cap
        hatBrim.fillColor = accent
        hatBrim.path = ellipse(
            PetPoint(x: baseX, y: domeY + r * 0.02), hw * 1.02,
            r * 0.16)
        let topY = domeY + r * 0.62 * squashY
        func disc(_ layer: CAShapeLayer, _ x: Double, _ y: Double,
                  _ rad: Double, _ fill: CGColor) {
            layer.fillColor = fill
            layer.path = ellipse(PetPoint(x: x, y: y), rad, rad)
        }
        func triangle(_ layer: CAShapeLayer, _ cx: Double,
                      _ cy: Double, _ w: Double, _ h: Double,
                      _ fill: CGColor, flip: Bool = false) {
            let s = flip ? -1.0 : 1.0
            let path = CGMutablePath()
            path.move(to: pt(PetPoint(x: cx, y: cy + s * h / 2)))
            path.addLine(to: pt(PetPoint(x: cx - w / 2,
                                         y: cy - s * h / 2)))
            path.addLine(to: pt(PetPoint(x: cx + w / 2,
                                         y: cy - s * h / 2)))
            path.closeSubpath()
            layer.fillColor = fill
            layer.path = path
        }
        func starPath(_ cx: Double, _ cy: Double,
                      _ rad: Double) -> CGPath {
            let path = CGMutablePath()
            for i in 0..<10 {
                let a = Double.pi / 2 + Double(i) * Double.pi / 5
                let rr = i % 2 == 0 ? rad : rad * 0.45
                let p = PetPoint(x: cx + cos(a) * rr,
                                 y: cy + sin(a) * rr)
                if i == 0 { path.move(to: pt(p)) }
                else { path.addLine(to: pt(p)) }
            }
            path.closeSubpath()
            return path
        }
        switch motif {
        case "fu", "star":
            bell.fillColor = accent
            bell.path = starPath(baseX + sin(tilt) * r * 0.2,
                                 topY, r * 0.26)
            scarf.fillColor = capColor
            scarf.path = ellipse(
                PetPoint(x: baseX, y: c.y - r * 0.74 * squashY),
                r * 0.80 * squeeze, r * 0.16)
        case "lanterns":
            for (side, layer, inner) in
                [(-1.0, earL, earInnerL), (1.0, earR, earInnerR)] {
                let x = baseX + side * hw * 1.05
                let y = domeY + r * 0.28 + sway * side
                layer.fillColor = capColor
                layer.path = ellipse(PetPoint(x: x, y: y),
                                     r * 0.30, r * 0.36)
                inner.fillColor = accent
                inner.path = ellipse(PetPoint(x: x, y: y),
                                     r * 0.16, r * 0.24)
            }
            disc(bell, baseX, topY, r * 0.16, accent)
        case "heart":
            disc(earL, baseX - r * 0.18 * squeeze, topY + r * 0.10,
                 r * 0.22, accent)
            disc(earR, baseX + r * 0.18 * squeeze, topY + r * 0.10,
                 r * 0.22, accent)
            triangle(bell, baseX, topY - r * 0.12, r * 0.62,
                     r * 0.55, accent, flip: true)
        case "flowers", "stars":
            let paths = (0..<4).map { _ in CGMutablePath() }
            for i in 0..<9 {
                let a = Double.pi * (0.12 + 0.76 * Double(i) / 8)
                let x = baseX + cos(a) * hw * 0.92
                let y = domeY + sin(a) * r * 0.58 * squashY
                if motif == "stars" {
                    paths[i % 4].addPath(starPath(x, y, r * 0.13))
                } else {
                    paths[i % 4].addPath(ellipse(
                        PetPoint(x: x, y: y), r * 0.13, r * 0.13))
                }
            }
            let cols = [accent, color(1, 0.85, 0.45),
                        color(0.65, 0.85, 1), color(1, 1, 1)]
            for (i, layer) in lightLayers.enumerated() {
                layer.fillColor = cols[i]
                layer.path = paths[i]
            }
        case "willow":
            let strandsPath = CGMutablePath()
            for i in -3...3 {
                let x = baseX + Double(i) * hw * 0.26
                strandsPath.move(to: pt(PetPoint(
                    x: x, y: domeY + r * 0.42 * squashY)))
                strandsPath.addQuadCurve(
                    to: pt(PetPoint(
                        x: x + sway + Double(i) * 1.5,
                        y: domeY - r * 0.55)),
                    control: pt(PetPoint(
                        x: x + Double(i) * 3,
                        y: domeY - r * 0.05)))
            }
            scarfTail.fillColor = nil
            scarfTail.strokeColor = accent
            scarfTail.lineWidth = 2.4
            scarfTail.lineCap = .round
            scarfTail.path = strandsPath
        case "pinwheel":
            let cx = baseX + hw * 0.75, cy = topY + r * 0.25
            let cols = [color(0.95, 0.35, 0.35),
                        color(1, 0.80, 0.25),
                        color(0.35, 0.85, 0.55),
                        color(0.40, 0.65, 1)]
            for i in 0..<4 {
                let a = clock * 2.2 + Double(i) * Double.pi / 2
                let tip = PetPoint(x: cx + cos(a) * r * 0.42,
                                   y: cy + sin(a) * r * 0.42)
                let path = CGMutablePath()
                path.move(to: pt(PetPoint(x: cx, y: cy)))
                path.addLine(to: pt(tip))
                path.addLine(to: pt(PetPoint(
                    x: cx + cos(a + 0.7) * r * 0.20,
                    y: cy + sin(a + 0.7) * r * 0.20)))
                path.closeSubpath()
                lightLayers[i].fillColor = cols[i]
                lightLayers[i].path = path
            }
            disc(bell, cx, cy, r * 0.09, color(1, 1, 1))
        case "zongzi":
            triangle(hatCone, baseX + sin(tilt) * r * 0.2,
                     topY + r * 0.18, r * 0.85, r * 0.80, capColor)
            disc(bell, baseX, topY + r * 0.10, r * 0.13, accent)
        case "rabbitMoon":
            for (side, ear, inner) in
                [(-1.0, earL, earInnerL), (1.0, earR, earInnerR)] {
                let x = baseX + side * r * 0.42 * squeeze
                ear.fillColor = color(1, 0.98, 0.96)
                ear.path = ellipse(
                    PetPoint(x: x + sin(tilt) * r * 0.3,
                             y: topY + r * 0.42),
                    r * 0.17, r * 0.52)
                inner.fillColor = color(0.99, 0.76, 0.82)
                inner.path = ellipse(
                    PetPoint(x: x + sin(tilt) * r * 0.3,
                             y: topY + r * 0.40),
                    r * 0.09, r * 0.38)
            }
            disc(bell, baseX + hw * 0.85, topY + r * 0.35,
                 r * 0.24, accent)
            disc(hatPom, baseX + hw * 0.98, topY + r * 0.42,
                 r * 0.20, capColor)
        case "pumpkin":
            disc(hatCone, baseX, topY + r * 0.05, r * 0.42, capColor)
            triangle(bell, baseX, topY + r * 0.52, r * 0.22,
                     r * 0.30, accent)
            disc(earInnerL, baseX - r * 0.18, topY + r * 0.12,
                 r * 0.08, color(0.15, 0.10, 0.08))
            disc(earInnerR, baseX + r * 0.18, topY + r * 0.12,
                 r * 0.08, color(0.15, 0.10, 0.08))
        case "feather":
            let feather = CGMutablePath()
            feather.move(to: pt(PetPoint(x: baseX + hw * 0.4,
                                         y: topY)))
            feather.addQuadCurve(
                to: pt(PetPoint(x: baseX + hw * 0.95 + sway,
                                y: topY + r * 0.85)),
                control: pt(PetPoint(x: baseX + hw * 0.95,
                                     y: topY + r * 0.35)))
            feather.addQuadCurve(
                to: pt(PetPoint(x: baseX + hw * 0.4, y: topY)),
                control: pt(PetPoint(x: baseX + hw * 0.55,
                                     y: topY + r * 0.45)))
            feather.closeSubpath()
            earR.fillColor = accent
            earR.path = feather
            disc(bell, baseX, topY, r * 0.15, accent)
        case "cake":
            hatCone.fillColor = color(1, 0.96, 0.90)
            hatCone.path = ellipse(
                PetPoint(x: baseX, y: topY + r * 0.10),
                r * 0.55 * squeeze, r * 0.30)
            let cols = [color(0.95, 0.35, 0.45),
                        color(1, 0.80, 0.30),
                        color(0.40, 0.80, 1),
                        color(0.45, 0.90, 0.55)]
            for i in 0..<3 {
                let x = baseX + Double(i - 1) * r * 0.34 * squeeze
                let flame = CGMutablePath()
                flame.addPath(ellipse(
                    PetPoint(x: x, y: topY + r * 0.52
                        + sin(clock * 6 + Double(i)) * 1.2),
                    r * 0.09, r * 0.16))
                lightLayers[i].fillColor = cols[i]
                lightLayers[i].path = flame
            }
            disc(bell, baseX, topY + r * 0.08, r * 0.12, accent)
        default:
            disc(bell, baseX, topY, r * 0.18, accent)
        }
    }

    /// Character grab: a tentacle stretches toward the watched
    /// content, plucks the changed frame's real characters and
    /// flies them into the body (PetCharGrab timeline).
    private func drawCharGrab() {
        guard let start = grabStart, !grabChars.isEmpty else {
            grabLayer.path = nil
            for glyph in glyphLayers { glyph.isHidden = true }
            return
        }
        let elapsed = clock - start
        let c = center, r = radius
        let dir = grabDirection.unit
        let ext = PetCharGrab.extensionAmount(elapsed: elapsed)
        let root = c + dir * (r * 0.55)
        var tip = petMix(root,
                         PetCharGrab.grabPoint(center: c,
                                               direction: dir,
                                               radius: r),
                         ext)
        tip.x = petClamp(tip.x, 8, Double(bounds.width) - 8)
        tip.y = petClamp(tip.y, 8, Double(bounds.height) - 8)
        if ext > 0.03 {
            let mid = petMix(root, tip, 0.5)
                + dir.normal * (sin(clock * 9) * 3)
                + PetPoint(x: 0, y: -ext * 4)
            let path = CGMutablePath()
            taper([root, mid, tip], r * 0.44, r * 0.24,
                  r * 0.30, into: path)
            path.addPath(ellipse(tip, r * 0.30, r * 0.30))
            grabLayer.path = path
        } else {
            grabLayer.path = nil
        }
        for (index, glyph) in glyphLayers.enumerated() {
            guard index < grabChars.count,
                  let particle = PetCharGrab.particle(
                    index: index, count: grabChars.count,
                    elapsed: elapsed, center: c,
                    direction: dir, radius: r) else {
                glyph.isHidden = true
                continue
            }
            let scale = particle.scale * grabScale
            glyph.string = String(grabChars[index])
            glyph.fontSize = 20 * scale
            glyph.contentsScale = window?.backingScaleFactor ?? 2
            let w = 32 * scale, h = 25 * scale
            // Keep glyphs inside the sprite on every edge
            // (top attach grabs downward past the bottom).
            let gx = petClamp(particle.position.x, w / 2 + 2,
                              Double(bounds.width) - w / 2 - 2)
            let gy = petClamp(particle.position.y, h / 2 + 2,
                              Double(bounds.height) - h / 2 - 2)
            glyph.frame = CGRect(
                x: gx - w / 2, y: gy - h / 2,
                width: w, height: h)
            glyph.opacity = Float(particle.alpha)
            glyph.setAffineTransform(CGAffineTransform(
                rotationAngle: sin(clock * 7 + Double(index)) * 0.18))
            glyph.isHidden = false
        }
    }

    // MARK: - Face (Tako's looks, Resona's colours)

    private func drawFace() {
        let c = center, r = radius
        let pop = max(mood.pop, localPop)
        // Face sloshes inside the body under acceleration.
        let slosh = PetPoint(x: Double(state.faceSlosh.width) * 0.55,
                             y: -Double(state.faceSlosh.height) * 0.55)
        let eye = c + PetPoint(x: r * 0.08, y: r * 0.14) + slosh
        let wide = 1 + pop * 0.22 + (isDragged ? 0.12 : 0)
        func across(_ p: PetPoint) -> (PetPoint, Double) {
            let q = (p - c) * (1 / r)
            let t = PetFaceTurn.turned(x: q.x, y: q.y, turn: turn)
            return (PetPoint(x: c.x + t.x * r, y: p.y), t.squeeze)
        }
        let (left, squeezeL) = across(eye + PetPoint(x: -r * 0.33, y: r * 0.02))
        let (right, squeezeR) = across(eye + PetPoint(x: r * 0.33, y: -r * 0.05))
        let lRX = r * 0.30 * wide * squeezeL, lRY = r * 0.37 * wide
        let rRX = r * 0.25 * wide * squeezeR, rRY = r * 0.32 * wide
        let happy = mood.isHappy && !mood.isDizzy
        if happy {
            // Pleased: eyes squeezed into two upward arcs.
            func arc(_ p: PetPoint, _ w: Double) -> CGPath {
                let q = CGMutablePath()
                q.move(to: pt(p + PetPoint(x: -w, y: -w * 0.2)))
                q.addQuadCurve(to: pt(p + PetPoint(x: w, y: -w * 0.2)),
                               control: pt(p + PetPoint(x: 0, y: w * 1.2)))
                q.addQuadCurve(to: pt(p + PetPoint(x: -w, y: -w * 0.2)),
                               control: pt(p + PetPoint(x: 0, y: w * 0.45)))
                q.closeSubpath()
                return q
            }
            eyeL.path = arc(left, lRX)
            eyeR.path = arc(right, rRX)
        } else if isSleeping {
            // Eyes shut: two soft downward curves.
            func shut(_ p: PetPoint, _ w: Double) -> CGPath {
                let q = CGMutablePath()
                q.move(to: pt(p + PetPoint(x: -w, y: 0)))
                q.addQuadCurve(to: pt(p + PetPoint(x: w, y: 0)),
                               control: pt(p + PetPoint(x: 0, y: -w * 0.7)))
                q.addQuadCurve(to: pt(p + PetPoint(x: -w, y: 0)),
                               control: pt(p + PetPoint(x: 0, y: -w * 0.32)))
                q.closeSubpath()
                return q
            }
            eyeL.path = shut(left, lRX)
            eyeR.path = shut(right, rRX)
        } else {
            eyeL.path = ellipse(left, lRX, max(0.7, lRY * lid))
            eyeR.path = ellipse(right, rRX, max(0.7, rRY * lid))
        }
        let open = !happy && !isSleeping
        let showing = lid > 0.3 && open && !mood.isDizzy
        // The lid's shadow in the eye.
        eyeShadeL.path = open ? ellipse(left, lRX, max(0.7, lRY * lid))
            .subtracting(ellipse(left + PetPoint(x: 0, y: -r * 0.07),
                                 lRX * 1.04, max(0.7, lRY * lid))) : nil
        eyeShadeR.path = open ? ellipse(right, rRX, max(0.7, rRY * lid))
            .subtracting(ellipse(right + PetPoint(x: 0, y: -r * 0.07),
                                 rRX * 1.04, max(0.7, rRY * lid))) : nil
        let pL = left + gaze * (lRX * 0.43)
        let pR = right + gaze * (rRX * 0.43)
        let pupilBoost = state.isDropTargeted ? 1.25 : 1.0
        let prL = lRX * 0.5 * pupilBoost, prR = rRX * 0.5 * pupilBoost
        pupilL.path = showing ? ellipse(pL, prL, prL) : nil
        pupilR.path = showing ? ellipse(pR, prR, prR) : nil
        func shine(_ p: PetPoint, _ pr: Double) -> CGPath {
            ellipse(p + PetPoint(x: -pr * 0.32, y: pr * 0.36),
                    pr * 0.27, pr * 0.27)
        }
        sparkL.path = showing ? shine(pL, prL) : nil
        sparkR.path = showing ? shine(pR, prR) : nil

        // Dizzy: the pupils become spirals, slowly turning.
        if mood.isDizzy {
            let spin = CGMutablePath()
            for (p, size) in [(left, lRX), (right, rRX)] {
                var a = 0.0
                spin.move(to: pt(p))
                while a < 14 {
                    a += 0.45
                    let radiusHere = a * size * 0.06
                    spin.addLine(to: pt(p + PetPoint(
                        x: cos(a + clock * 5), y: sin(a + clock * 5))
                        * radiusHere))
                }
            }
            swirl.lineWidth = max(0.9, r * 0.055)
            swirl.path = spin
        } else {
            swirl.path = nil
        }

        // Heavy upper lids, only where they cover the white.
        func lidShape(_ p: PetPoint, _ rx: Double, _ ry: Double) -> CGPath? {
            guard heavy > 0.03, open, !mood.isDizzy else { return nil }
            let top = p.y + ry + 1.5
            let bottom = p.y + ry - ry * 2 * heavy
            let q = CGMutablePath()
            q.move(to: pt(PetPoint(x: p.x - rx - 1.5, y: top)))
            q.addLine(to: pt(PetPoint(x: p.x + rx + 1.5, y: top)))
            q.addLine(to: pt(PetPoint(x: p.x + rx + 1.5, y: bottom)))
            q.addQuadCurve(to: pt(PetPoint(x: p.x - rx - 1.5, y: bottom)),
                           control: pt(PetPoint(x: p.x, y: bottom - r * 0.04)))
            q.closeSubpath()
            return q.intersection(
                ellipse(p, rx + 0.8, max(0.7, ry * lid) + 0.8))
        }
        lidL.path = lidShape(left, lRX, lRY)
        lidR.path = lidShape(right, rRX, rRY)

        // Blush only when pleased (Tako is black and white; the
        // rosy cheek is Resona's, kept for happy/pat moments).
        let blushAlpha: Float = happy || state.isPatting ? 1 : 0
        blushL.opacity = blushAlpha
        blushR.opacity = blushAlpha
        if blushAlpha > 0 {
            blushL.path = ellipse(
                PetPoint(x: eye.x - r * 0.58, y: eye.y - r * 0.34),
                r * 0.15, r * 0.085)
            blushR.path = ellipse(
                PetPoint(x: eye.x + r * 0.58, y: eye.y - r * 0.34),
                r * 0.15, r * 0.085)
        }

        drawMouth(eye: eye, pop: pop)
    }

    private func drawMouth(eye: PetPoint, pop: Double) {
        let r = radius
        let q = (eye + PetPoint(x: 0, y: -r * 0.5) - center) * (1 / r)
        let turned = PetFaceTurn.turned(x: q.x, y: q.y, turn: turn)
        let m = PetPoint(x: center.x + turned.x * r, y: eye.y - r * 0.5)
        let path = CGMutablePath()
        // Left resting on it for a moment, it starts nibbling the
        // cursor; a pop bares the teeth too.
        let chomp = hoverTime > 1
            ? abs(sin(clock * 11)) * 0.75 + 0.15 : pop
        if mood.isHappy {
            // A wide open smile.
            path.move(to: pt(m + PetPoint(x: -r * 0.24, y: r * 0.02)))
            path.addQuadCurve(to: pt(m + PetPoint(x: r * 0.24, y: r * 0.02)),
                              control: pt(m + PetPoint(x: 0, y: -r * 0.05)))
            path.addQuadCurve(to: pt(m + PetPoint(x: -r * 0.24, y: r * 0.02)),
                              control: pt(m + PetPoint(x: 0, y: -r * 0.36)))
            path.closeSubpath()
        } else if mood.isOops {
            // An awkward little frown.
            path.move(to: pt(m + PetPoint(x: -r * 0.15, y: -r * 0.08)))
            path.addQuadCurve(to: pt(m + PetPoint(x: r * 0.15, y: -r * 0.08)),
                              control: pt(m + PetPoint(x: 0, y: r * 0.04)))
            path.addQuadCurve(to: pt(m + PetPoint(x: -r * 0.15, y: -r * 0.08)),
                              control: pt(m + PetPoint(x: 0, y: -r * 0.04)))
            path.closeSubpath()
        } else if mood.isGuilty {
            // Whistling innocently, off to one side.
            path.addPath(ellipse(m + PetPoint(x: r * 0.2, y: -r * 0.04),
                                 r * 0.07, r * 0.08))
        } else if (armOut > 6 || mood.isSmirking) && chomp <= 0.14
                    && !state.isRecording {
            // The smirk.
            path.move(to: pt(m + PetPoint(x: -r * 0.2, y: -r * 0.05)))
            path.addQuadCurve(to: pt(m + PetPoint(x: r * 0.27, y: r * 0.09)),
                              control: pt(m + PetPoint(x: r * 0.08, y: -r * 0.1)))
            path.addQuadCurve(to: pt(m + PetPoint(x: -r * 0.2, y: -r * 0.05)),
                              control: pt(m + PetPoint(x: r * 0.08, y: -r * 0.19)))
            path.closeSubpath()
        } else if mood.isPuddle {
            path.addRect(CGRect(x: m.x - r * 0.16, y: m.y - 0.55,
                                width: r * 0.32, height: 1.1))
        } else if isSleeping {
            path.addPath(ellipse(
                m + PetPoint(x: 0, y: -r * 0.05), r * 0.07,
                r * 0.07 * (1 + 0.5 * sin(clock * 1.1))))
        } else if mood.isYawning {
            path.addPath(ellipse(m + PetPoint(x: 0, y: -r * 0.08),
                                 r * 0.16, r * 0.24))
        } else if mood.isDizzy {
            path.move(to: pt(m + PetPoint(x: -r * 0.24, y: 0)))
            for i in 1...4 {
                let up: Double = i % 2 == 0 ? 1 : -1
                path.addQuadCurve(
                    to: pt(m + PetPoint(x: -r * 0.24 + r * 0.12 * Double(i), y: 0)),
                    control: pt(m + PetPoint(
                        x: -r * 0.3 + r * 0.12 * Double(i), y: up * r * 0.1)))
            }
            for i in (0...3).reversed() {
                path.addLine(to: pt(m + PetPoint(
                    x: -r * 0.24 + r * 0.12 * Double(i), y: -r * 0.02)))
            }
            path.closeSubpath()
        } else if chomp > 0.14 && !state.isRecording {
            // Venom teeth.
            let w = r * (0.34 + chomp * 0.16)
            let h = r * (0.06 + chomp * 0.3)
            let teeth = 4
            let step = (w * 2) / Double(teeth)
            path.move(to: pt(m + PetPoint(x: -w, y: 0)))
            for i in 0..<teeth {
                path.addLine(to: pt(m + PetPoint(
                    x: -w + step * (Double(i) + 0.5), y: r * 0.07)))
                path.addLine(to: pt(m + PetPoint(
                    x: -w + step * (Double(i) + 1), y: 0)))
            }
            path.addQuadCurve(to: pt(m + PetPoint(x: -w, y: 0)),
                              control: pt(m + PetPoint(x: 0, y: -h * 2)))
            path.closeSubpath()
        } else if isDragged || isThrown {
            // Surprised O, wider the faster it flies.
            let speed = Double(hypot(state.velocity.width, state.velocity.height))
            let s = petClamp(speed / 900, 0.09, 0.2) * r
            path.addPath(ellipse(m + PetPoint(x: 0, y: -r * 0.05),
                                 s * 0.85, s))
        } else if state.isWhispering {
            path.addPath(ellipse(m + PetPoint(x: -r * 0.12, y: 0),
                                 r * 0.06, r * 0.07))
        } else if state.isRecording && !state.isPaused {
            // Listening: a small o that breathes with the voice.
            let s = r * (0.05 + 0.06 * min(1, state.level * 1.6))
            path.addPath(ellipse(m, s * 0.85, s))
        } else {
            // A smile as one soft stroke with round ends; smaller
            // and flatter while thinking.
            let w = r * (state.isThinking ? 0.1 : 0.19)
            let h = r * (state.isThinking ? 0.03 : 0.16)
            let arc = CGMutablePath()
            arc.move(to: pt(m + PetPoint(x: -w, y: 0)))
            arc.addQuadCurve(to: pt(m + PetPoint(x: w, y: 0)),
                             control: pt(m + PetPoint(x: 0, y: -h)))
            path.addPath(arc.copy(strokingWithWidth: max(1.1, r * 0.075),
                                  lineCap: .round, lineJoin: .round,
                                  miterLimit: 1))
        }
        mouth.path = path
    }

    private func drawBitsAndScenes() {
        let bits = CGMutablePath()
        for drop in particles.drops {
            let stretch = 1 + min(1, drop.velocity.length / 500)
            bits.addPath(ellipse(drop.position,
                                 drop.radius / stretch.squareRoot(),
                                 drop.radius * stretch.squareRoot()))
        }
        for stain in particles.stains {
            let r = stain.radius * min(1, stain.life / 0.9)
            bits.addPath(ellipse(stain.position, r * 0.8, r * 1.5))
        }
        if state.isWatching, state.isRecording, strands.stuck[1] {
            // A bead of goo travels down the middle strand while
            // it reads the window.
            let p = (clock * 0.9).truncatingRemainder(dividingBy: 1)
            let anchor = anchorPoint(1, edge: state.attachedEdge)
            let bead = 1.2 + 2 * sin(p * .pi)
            bits.addPath(ellipse(petMix(anchor, center, p), bead, bead))
        }
        bitsLayer.path = bits.isEmpty ? nil : bits

        let ink = CGMutablePath()
        for puff in particles.ink {
            let size = puff.radius * min(1, puff.life / 0.45)
            ink.addPath(ellipse(puff.position, size, size))
        }
        inkLayer.path = ink.isEmpty ? nil : ink

        // Doodle scene: the arm draws, the line stays a moment.
        if mood.scene == .doodle {
            let points = doodlePoints()
            let progress = doodleProgress() * Double(max(1, points.count - 1))
            let count = min(points.count, Int(progress) + 1)
            let line = CGMutablePath()
            let fill = CGMutablePath()
            if let first = points.first {
                line.move(to: pt(first))
                for (i, p) in points.prefix(count).dropFirst().enumerated() {
                    line.addLine(to: pt(p))
                    fill.addPath(ellipse(
                        p, radius * (i % 2 == 0 ? 0.045 : 0.065),
                        radius * 0.05))
                }
                if count < points.count {
                    line.addLine(to: pt(doodlePoint()))
                }
            }
            idleLines.lineWidth = max(1, radius * 0.11)
            idleLines.path = line
            idleInk.path = fill
            let remaining = mood.sceneUntil - mood.clock
            idleLines.opacity = Float(petClamp(remaining / 1.5, 0, 1))
            idleInk.opacity = idleLines.opacity
        } else {
            idleLines.path = nil
            idleInk.path = nil
        }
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
        // Sleeping: Z's rise, sway and grow, two taking turns.
        if isSleeping {
            let path = CGMutablePath()
            for k in 0..<2 {
                let age = (clock + Double(k) * 1.5)
                    .truncatingRemainder(dividingBy: 3)
                guard age < 2.2 else { continue }
                let start = c + PetPoint(x: r * 0.7, y: r * 0.8)
                let p = start + PetPoint(
                    x: (5.0 / 3) * (cos((2.2 - age) * 3) - cos(2.2 * 3)),
                    y: 11 * age)
                let s = 2 + age * 1.1
                path.move(to: pt(p + PetPoint(x: -s, y: s)))
                path.addLine(to: pt(p + PetPoint(x: s, y: s)))
                path.addLine(to: pt(p + PetPoint(x: -s, y: -s)))
                path.addLine(to: pt(p + PetPoint(x: s, y: -s)))
            }
            zLayer.path = path
            zLayer.opacity = 0.9
        } else {
            zLayer.path = nil
            zLayer.opacity = 0
        }
    }
}
