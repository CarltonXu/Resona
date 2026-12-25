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
    // Wardrobe detail/particle layers (2026-12-24 redo):
    // shading/trim/stitch bands, front details, splash crown,
    // tongue, airborne particles (snow/stars/hearts/bubbles/
    // confetti), and one text layer (the Spring Festival fu).
    private let detailA = CAShapeLayer(), detailB = CAShapeLayer()
    private let detailC = CAShapeLayer()
    private let splashLayer = CAShapeLayer()
    private let tongueLayer = CAShapeLayer()
    private let particleLayer = CAShapeLayer()
    // Deep-redesign prop layers: silhouette changers behind
    // the goo (wings/cape/cloud/boat), held props in front,
    // and a dedicated water layer (ripples/drops/spout arcs).
    private let propBack = CAShapeLayer()
    private let propBackDetail = CAShapeLayer()
    private let propFront = CAShapeLayer()
    private let propFrontDetail = CAShapeLayer()
    private let waterLayer = CAShapeLayer()
    private let outfitText = CATextLayer()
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
    // Wardrobe entrance + loose-part springs (Tako Costume):
    // ear splay, hat-tip swing, whale tail lift/wag, splash
    // crowns and thrown drops, spout timing.
    private var lastOutfit: PetOutfit?
    private var outfitSeenOnce = false
    private var dressAt: Double = -10
    private var entranceBeatsFired: Set<Int> = []
    private var earSplay: [Double] = [0.1, 0.1]
    private var earSplayV: [Double] = [0, 0]
    private var hatSwing: Double = 0
    private var hatSwingV: Double = 0
    private var santaBend: Double = 0.86
    private var santaBendV: Double = 0
    private var bellSwing: Double = 0
    private var bellSwingV: Double = 0
    private var scarfSwing: Double = 0
    private var scarfSwingV: Double = 0
    private var lastVelocity = PetPoint.zero
    private var tailLift: Double = 0
    private var tailLiftV: Double = 0
    private var wagPhase: Double = 0
    private var spoutAt: Double = -10
    private var spoutPower: Double = 1
    private var splashEvents: [(start: Double, widthRadii: Double)] = []
    private var waterDrops: [(p: PetPoint, v: PetPoint,
                              r: Double, life: Double)] = []
    private var wasSleepingForOutfit = false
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
        root.insertSublayer(propBack, below: liquid)
        root.insertSublayer(propBackDetail, below: liquid)
        root.insertSublayer(outfitBack, below: liquid)
        for layer in [earL, earR, earInnerL, earInnerR, hood,
                      detailA, detailB, hatCone, hatBrim, hatPom,
                      bell, spout] {
            root.addSublayer(layer)
        }
        outfitText.alignmentMode = .center
        outfitText.isHidden = true
        root.addSublayer(outfitText)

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
                      apronMark, detailC, tongueLayer,
                      propFront, propFrontDetail, waterLayer,
                      splashLayer, particleLayer] + lightLayers {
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
        if newState.outfit != lastOutfit {
            let first = !outfitSeenOnce
            outfitSeenOnce = true
            lastOutfit = newState.outfit
            // Putting one on is worth showing off; starting up
            // dressed is not (Tako Costume.check). Bare (nil)
            // gets no show.
            if !first, let outfit = newState.outfit, !isSleeping {
                startOutfitEntrance(outfit)
            }
        }
        if wasSleepingForOutfit, !isSleeping,
           state.outfit == .santa {
            // Waking in the Santa hat shakes the settled snow
            // off (Tako Yule): hat/bell swing impulse.
            hatSwingV += 7; bellSwingV += 14; scarfSwingV -= 4
        }
        wasSleepingForOutfit = isSleeping
        if newState.charGrabSeq != lastGrabSeq {
            lastGrabSeq = newState.charGrabSeq
            startCharGrab(newState)
        }
        updatePace()
    }

    /// Outfit entrance (Tako showOff): whale splash + pop-on
    /// beats, corgi ear-flap wiggle, Santa hat drop + bell
    /// swing, festival pop with motif particles. Timeline in
    /// PetOutfitEntrance; beats fire from step().
    private func startOutfitEntrance(_ outfit: PetOutfit) {
        dressAt = clock
        entranceBeatsFired = []
        localPop = max(localPop, 0.7)
        skin?.kickAll(strength: 70,
                      phase: Double.random(in: 0...6.28))
        switch outfit {
        case .whale:
            splashEvents = [(start: clock, widthRadii: 2.6)]
            throwWaterDrops(count: 6, widthRadii: 2.6)
        case .corgi:
            earSplayV = [-7, 7]
            if behaviourIsResting, !state.isRecording,
               !state.isWatching {
                startHop(velocity: 200)
            }
        case .santa:
            hatSwingV -= 2.5; bellSwingV += 9; santaBendV -= 4
        default:
            break
        }
        updatePace()
    }

    private func throwWaterDrops(count: Int, widthRadii: Double) {
        for i in 0..<count {
            let side: Double = i % 2 == 0 ? -1 : 1
            let at = PetPoint(
                x: center.x + side * radius
                    * Double.random(in: 0.3...0.5) * widthRadii,
                y: groundY + radius * 0.2)
            waterDrops.append((
                p: at,
                v: PetPoint(
                    x: side * radius
                        * Double.random(in: 0.6...1.6),
                    y: radius * Double.random(in: 3.2...5.5)),
                r: radius * Double.random(in: 0.10...0.14),
                life: 1.2))
        }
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
            // The whale girl comes down with a splash (Tako
            // landsInWater): crown + drops sized by the fall.
            if state.outfit == .whale,
               let splash = PetOutfitEntrance.landingSplash(
                   speed: speed) {
                splashEvents.append((start: clock,
                                     widthRadii: splash.widthRadii))
                throwWaterDrops(count: splash.drops,
                                widthRadii: splash.widthRadii)
            }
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
                || grabStart != nil
                || (state.outfit.map {
                    clock - dressAt
                        < PetOutfitEntrance.duration(outfit: $0)
                } ?? false)
                || !splashEvents.isEmpty || !waterDrops.isEmpty
                || PetOutfitEntrance.spoutHeight(
                    elapsed: clock - spoutAt,
                    power: spoutPower) > 0.01,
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
        stepOutfit(dt: dt)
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

    /// Loose-part springs and entrance beats (Tako Costume /
    /// Yule / Whale): ears, hat tip, tail lift, water drops.
    private func stepOutfit(dt: Double) {
        func spring(_ x: inout Double, _ v: inout Double,
                    goal: Double, k: Double, damping: Double) {
            let steps = max(1, Int((dt * 240).rounded(.up)))
            let h = dt / Double(steps)
            for _ in 0..<steps {
                v += ((goal - x) * k - v * damping) * h
                x += v * h
            }
        }
        // Corgi ears say the mood (Tako drawCorgi): droop in
        // sleep, flat when caught/sorry, flap when pleased,
        // laid back when petted/carried, perked on a pop.
        let petted = state.isHovered && !isDragged
        var splay = 0.1
        if isSleeping { splay = 1.05 }
        else if mood.isGuilty { splay = 1.15 }
        else if petted || isDragged { splay = 0.85 }
        else if mood.isOops { splay = 0.8 }
        else if localPop > 0.3 { splay = -0.1 }
        else if mood.isHappy { splay = 0.3 + 0.28 * sin(clock * 16) }
        for e in 0..<2 {
            let side: Double = e == 0 ? -1 : 1
            spring(&earSplay[e], &earSplayV[e],
                   goal: side * splay
                       + petClamp(-Double(state.velocity.width) / 700,
                                  -0.7, 0.7),
                   k: 240, damping: 10)
        }
        // Santa: bend/swing/bell/scarf separate springs
        // (Tako Christmas.swift constants), driven by body
        // velocity + vertical jolt so dragging lags the tip,
        // rings the bell on its own phase, streams scarf.
        let vel = PetPoint(x: Double(state.velocity.width),
                           y: Double(state.velocity.height))
        let accelY = dt > 0 ? (vel.y - lastVelocity.y) / dt : 0
        let jolt = PetSantaPhysics.joltImpulse(
            accelerationY: accelY)
        santaBendV += jolt.bend
        bellSwingV += jolt.bell
        spring(&santaBend, &santaBendV,
               goal: PetSantaPhysics.bendGoal(
                   sleeping: isSleeping,
                   sorry: mood.isGuilty || mood.isOops,
                   pop: localPop, happy: mood.isHappy,
                   grabbed: isDragged),
               k: 120, damping: 7.5)
        spring(&hatSwing, &hatSwingV,
               goal: PetSantaPhysics.swingGoal(
                   velocityX: vel.x,
                   thinking: state.isThinking,
                   listening: state.isRecording,
                   working: state.isWatching, clock: clock),
               k: 150, damping: 7)
        spring(&bellSwing, &bellSwingV,
               goal: PetSantaPhysics.bellGoal(
                   swing: hatSwing, velocityX: vel.x),
               k: 240, damping: 4.5)
        spring(&scarfSwing, &scarfSwingV,
               goal: PetSantaPhysics.scarfGoal(
                   velocityX: vel.x, velocityY: vel.y),
               k: 110, damping: 6)
        lastVelocity = vel
        // Whale tail lift/wag by mood (Tako whaleTail).
        var lift = 0.0, wagSpeed = 2.4
        if isSleeping { lift = -0.45; wagSpeed = 1 }
        else if mood.isGuilty { lift = -0.7; wagSpeed = 20 }
        else if isDragged { lift = -0.5; wagSpeed = 9 }
        else if mood.isDizzy { lift = -0.2; wagSpeed = 5 }
        else if petted { lift = 0.25; wagSpeed = 18 }
        else if mood.isHappy { lift = 0.2; wagSpeed = 12 }
        else if mood.isOops { lift = -0.45; wagSpeed = 2 }
        else if state.isThinking { lift = 0.15; wagSpeed = 1.4 }
        else if state.isWatching { lift = 0.3; wagSpeed = 3 }
        else if isCrawling { lift = 0.1; wagSpeed = 4.5 }
        spring(&tailLift, &tailLiftV, goal: lift, k: 200,
               damping: 12)
        wagPhase += wagSpeed * dt
        // Water drops fall and die at the ground/body.
        for i in waterDrops.indices.reversed() {
            waterDrops[i].life -= dt
            waterDrops[i].v.y -= radius * 26 * dt
            waterDrops[i].p = waterDrops[i].p
                + waterDrops[i].v * dt
            if waterDrops[i].life <= 0
                || waterDrops[i].p.y < groundY {
                waterDrops.remove(at: i)
            }
        }
        splashEvents.removeAll { clock - $0.start > 0.8 }
        // Entrance beats.
        guard let outfit = state.outfit else { return }
        let elapsed = clock - dressAt
        func beat(_ index: Int, at: Double, _ fire: () -> Void) {
            if elapsed >= at, !entranceBeatsFired.contains(index) {
                entranceBeatsFired.insert(index)
                fire()
            }
        }
        switch outfit {
        case .whale:
            beat(1, at: PetOutfitEntrance.whaleApronAt) {
                self.skin?.kickAll(
                    strength: 32,
                    phase: Double.random(in: 0...6.28))
            }
            beat(2, at: PetOutfitEntrance.whaleTailAt) {
                self.skin?.kickAll(
                    strength: 32,
                    phase: Double.random(in: 0...6.28))
            }
            beat(3, at: PetOutfitEntrance.whaleSpoutAt) {
                self.spoutAt = self.clock
                self.spoutPower = 1
                self.skin?.kickAll(
                    strength: 40,
                    phase: Double.random(in: 0...6.28))
            }
            beat(4, at: PetOutfitEntrance.whaleCelebrateAt) {
                self.mood.celebrate()
                if self.behaviourIsResting,
                   !self.state.isRecording {
                    self.startHop(velocity: 210)
                }
            }
        case .corgi:
            beat(1, at: 0.5) {
                self.earSplayV = [6, -6]
                self.mood.celebrate()
            }
            beat(2, at: 1.0) {
                if self.behaviourIsResting,
                   !self.state.isRecording,
                   !self.state.isWatching {
                    self.startHop(velocity: 230)
                }
            }
        case .santa:
            beat(1, at: 0.45) {
                self.hatSwingV -= 8
                self.mood.celebrate()
            }
        default:
            beat(1, at: 0.4) { self.mood.celebrate() }
        }
        // Pleased whale spouts (not while petted — Tako).
        if outfit == .whale, mood.isHappy, !petted,
           clock - spoutAt > 2 {
            spoutAt = clock
            spoutPower = 0.8
        }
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

    /// Wardrobe following the skin, redrawn 2026-12-24 at
    /// Tako fidelity (Carlton: form and motion copy Tako,
    /// colour may stay Resona; a festival outfit that cannot
    /// be drawn this finely is deleted, not kept crude).
    /// Every piece rides the dome/body centre, so squash,
    /// breath, lean and the attached side-turn carry it;
    /// puddle/sleep flatten and tilt it. Tako's three:
    /// corgi hood with spring ears that say the mood, cream
    /// ruff + narrow blaze, stitch seam, tongue when pleased;
    /// Santa velvet bent-spine hat with sheen/shade/creases,
    /// fur-puff brim and pom, swinging gold bell, knitted
    /// scarf with knot, two lagging tails and fringe, fairy
    /// lights twinkling/chasing, snow settling while asleep;
    /// whale girl black forked tail lifting/wagging by mood
    /// behind the goo, lace apron with the little blue whale,
    /// spout, splash crown and drops, hearts/bubbles. The
    /// whale pieces are redrawn procedurally at Tako's
    /// placement/scale (apron low on the front, tail low on
    /// the back) rather than bundling Tako's art files.
    /// Entrances: PetOutfitEntrance (whale splash -> apron
    /// pop -> tail spring -> spout -> celebrate; corgi
    /// ear-flap wiggle; Santa hat drop + star puff; festival
    /// pop with motif particles). Festival outfits each get
    /// their own construction below — no shared cap+motif.
    private func drawOutfit() {
        for layer in [outfitBack, propBack, propBackDetail,
                      propFront, propFrontDetail, waterLayer,
                      earL, earR, earInnerL,
                      earInnerR, hood, hatCone, hatBrim, hatPom,
                      bell, scarf, scarfTail, scarfStripe, apron,
                      apronMark, spout, detailA, detailB,
                      detailC, splashLayer, tongueLayer,
                      particleLayer] + lightLayers {
            layer.path = nil
            layer.strokeColor = nil
            layer.fillColor = nil
            layer.shadowOpacity = 0
            layer.shadowRadius = 0
            layer.opacity = 1
            layer.lineDashPattern = nil
            layer.setAffineTransform(.identity)
        }
        outfitText.isHidden = true
        guard let outfit = state.outfit else { return }
        let c = center, r = radius
        let squashY = state.squash * (mood.isPuddle ? 0.55 : 1)
        let tilt = PetOutfitPolicy.tilt(turn: turn,
                                        leanX: leanCurrent.x,
                                        sleeping: isSleeping)
        let squeeze = petClamp(cos(turn), 0.72, 1)
        let baseX = c.x + turn * r * 0.30
        let domeY = c.y + r * 0.78 * squashY
        let elapsed = clock - dressAt
        func color(_ red: Double, _ green: Double,
                   _ blue: Double, _ alpha: Double = 1) -> CGColor {
            NSColor(srgbRed: red, green: green, blue: blue,
                    alpha: alpha).cgColor
        }
        func disc(_ layer: CAShapeLayer, _ x: Double, _ y: Double,
                  _ rx: Double, _ ry: Double, _ fill: CGColor) {
            layer.fillColor = fill
            layer.path = ellipse(PetPoint(x: x, y: y), rx, ry)
        }
        // Splash crown + drops ride above every outfit piece
        // (whale entrance/landing); drawn last in the whale
        // case and here for safety when she is mid-splash.
        func drawSplash() {
            // Tako water, not a solid crown: expanding ripple
            // rings on the surface, thin crown arcs rising and
            // falling back, and separate drops thrown to both
            // sides under gravity (throwWaterDrops/stepOutfit).
            let ripples = CGMutablePath()
            let arcs = CGMutablePath()
            for event in splashEvents {
                let elapsed = clock - event.start
                guard let shape = PetOutfitEntrance.splash(
                    elapsed: elapsed) else { continue }
                let w = event.widthRadii * r
                let baseY = groundY + 2
                for i in 0..<3 {
                    guard let ring = PetWhaleWater.ripple(
                        index: i, elapsed: elapsed) else { continue }
                    ripples.addPath(ellipse(
                        PetPoint(x: c.x, y: baseY),
                        w * 0.5 * ring.scale,
                        r * 0.13 * ring.scale + 1))
                }
                // Crown: 7 thin arcs, taller in the middle,
                // tips curling outward as they fall.
                for i in 0..<7 {
                    let f = Double(i) / 6 - 0.5
                    let x = c.x + f * w * 0.82 * shape.width
                    let h = r * 0.95 * shape.height
                        * (1 - abs(f) * 0.85)
                    arcs.move(to: pt(PetPoint(x: x, y: baseY)))
                    arcs.addQuadCurve(
                        to: pt(PetPoint(
                            x: x + f * r * 0.55,
                            y: baseY + h * 0.72)),
                        control: pt(PetPoint(
                            x: x + f * r * 0.12,
                            y: baseY + h)))
                }
                splashLayer.opacity = Float(shape.opacity)
            }
            waterLayer.fillColor = nil
            waterLayer.strokeColor = color(0.35, 0.75, 1, 0.75)
            waterLayer.lineWidth = 1.6
            waterLayer.lineCap = .round
            waterLayer.path = ripples.isEmpty ? nil : ripples
            let drops = CGMutablePath()
            for drop in waterDrops {
                // Teardrop stretched along velocity.
                let stretch = petClamp(
                    hypot(drop.v.x, drop.v.y) / (r * 5), 0.7, 1.8)
                drops.addPath(ellipse(
                    drop.p, drop.r * 0.75,
                    drop.r * stretch))
                drops.addPath(ellipse(
                    drop.p + PetPoint(x: -drop.r * 0.25,
                                      y: drop.r * 0.35),
                    drop.r * 0.28, drop.r * 0.28))
            }
            arcs.addPath(drops)
            if !arcs.isEmpty {
                splashLayer.fillColor = color(0.55, 0.88, 1, 0.92)
                splashLayer.strokeColor = color(0.25, 0.65, 1, 0.9)
                splashLayer.lineWidth = 2.2
                splashLayer.lineCap = .round
                splashLayer.path = arcs
            }
        }
        switch outfit {
        case .corgi:
            drawCorgi(baseX: baseX, domeY: domeY, squeeze: squeeze,
                      squashY: squashY, tilt: tilt, elapsed: elapsed)
        case .santa:
            drawSanta(baseX: baseX, domeY: domeY, squeeze: squeeze,
                      squashY: squashY, tilt: tilt, elapsed: elapsed)
        case .whale:
            drawWhale(baseX: baseX, domeY: domeY, squeeze: squeeze,
                      squashY: squashY, tilt: tilt, elapsed: elapsed)
            drawSplash()
        default:
            drawFestivalOutfit(outfit, baseX: baseX, domeY: domeY,
                               squeeze: squeeze, squashY: squashY,
                               tilt: tilt, elapsed: elapsed)
            drawFestivalProps(outfit, baseX: baseX, domeY: domeY,
                              squeeze: squeeze, squashY: squashY,
                              elapsed: elapsed)
        }
        _ = disc
        _ = color
    }

    private func outfitColor(_ red: Double, _ green: Double,
                             _ blue: Double,
                             _ alpha: Double = 1) -> CGColor {
        NSColor(srgbRed: red, green: green, blue: blue,
                alpha: alpha).cgColor
    }

    /// Corgi hood after Tako's drawCorgi: huge ears set wide,
    /// spring splay by mood, golden fur hood cut over the
    /// crown, cream ruff round the face, narrow blaze, stitch
    /// seam, rosy cheeks, tongue out when pleased.
    private func drawCorgi(baseX: Double, domeY: Double,
                           squeeze: Double, squashY: Double,
                           tilt: Double, elapsed: Double) {
        let c = center, r = radius
        let orange = outfitColor(0.91, 0.60, 0.29)
        let orangeDark = outfitColor(0.72, 0.42, 0.16)
        let pink = outfitColor(0.99, 0.76, 0.72)
        let cream = outfitColor(1, 0.97, 0.91)
        let ink = outfitColor(0.16, 0.10, 0.05)
        let pop = PetOutfitEntrance.popIn(elapsed: elapsed, at: 0)
        // Ears first (behind the hood edge): plump, rounded
        // tips, soft lumpy fur edge, pink inner set inward.
        for (index, side, ear, inner) in
            [(0, -1.0, earL, earInnerL), (1, 1.0, earR, earInnerR)] {
            let earSqueeze = PetFaceTurn.turned(
                x: side * 0.62, y: 0, turn: turn).squeeze
            let rootX = baseX + side * r * 0.58 * squeeze
            let rootY = domeY + r * 0.22 * squashY
            let angle = earSplay[index] + tilt * 0.5
            let dir = PetPoint(x: sin(angle) * side * -1
                                   + side * 0.35,
                               y: cos(angle)).unit
            let across = PetPoint(x: -dir.y, y: dir.x)
            let len = r * 1.02 * pop * (0.85 + 0.15 * squashY)
            let wid = r * 0.46 * earSqueeze
            func P(_ along: Double, _ sideOff: Double) -> PetPoint {
                PetPoint(x: rootX, y: rootY)
                    + dir * (along * len)
                    + across * (sideOff * wid * side)
            }
            let path = CGMutablePath()
            path.move(to: pt(P(0, -0.95)))
            path.addCurve(to: pt(P(0.92, -0.18)),
                          control1: pt(P(0.42, -1.05)),
                          control2: pt(P(0.88, -0.62)))
            path.addCurve(to: pt(P(1.0, 0.10)),
                          control1: pt(P(1.10, -0.02)),
                          control2: pt(P(1.06, 0.10)))
            path.addCurve(to: pt(P(0, 0.88)),
                          control1: pt(P(0.80, 0.78)),
                          control2: pt(P(0.38, 0.98)))
            path.closeSubpath()
            ear.fillColor = orange
            ear.strokeColor = ink
            ear.lineWidth = 1.2
            ear.lineJoin = .round
            ear.path = path
            let innerPath = CGMutablePath()
            innerPath.move(to: pt(P(0.20, -0.42)))
            innerPath.addCurve(to: pt(P(0.88, 0.0)),
                               control1: pt(P(0.50, -0.50)),
                               control2: pt(P(0.80, -0.20)))
            innerPath.addCurve(to: pt(P(0.22, 0.55)),
                               control1: pt(P(0.78, 0.48)),
                               control2: pt(P(0.44, 0.64)))
            innerPath.closeSubpath()
            inner.fillColor = pink
            inner.path = innerPath
        }
        // Hood over the crown, thinning to the cheeks.
        let hw = r * 1.04 * squeeze
        let cap = CGMutablePath()
        cap.move(to: pt(PetPoint(x: baseX - hw, y: domeY - r * 0.34)))
        cap.addQuadCurve(
            to: pt(PetPoint(x: baseX + hw, y: domeY - r * 0.34)),
            control: pt(PetPoint(
                x: baseX + sin(tilt) * r * 0.35,
                y: domeY + r * 1.38 * squashY * pop)))
        cap.addQuadCurve(
            to: pt(PetPoint(x: baseX - hw, y: domeY - r * 0.34)),
            control: pt(PetPoint(x: baseX, y: domeY + r * 0.28)))
        cap.closeSubpath()
        hood.fillColor = orange
        hood.path = cap
        // Fur shading: deeper orange low on both cheeks,
        // short strand strokes over the crown.
        let shade = CGMutablePath()
        for side in [-1.0, 1.0] {
            shade.addPath(ellipse(
                PetPoint(x: baseX + side * hw * 0.78,
                         y: domeY - r * 0.05),
                r * 0.26 * squeeze, r * 0.34 * squashY))
        }
        detailA.fillColor = orangeDark.copy(alpha: 0.35)
        detailA.path = shade
        let strands = CGMutablePath()
        for i in 0..<26 {
            let f = Double(i) / 25 - 0.5
            let x = baseX + f * hw * 1.7
            let y = domeY + r * (0.52 - abs(f) * 0.55) * squashY
            strands.move(to: pt(PetPoint(x: x, y: y)))
            strands.addLine(to: pt(PetPoint(
                x: x + sin(Double(i) * 2.7) * 1.6, y: y - r * 0.10)))
        }
        detailB.strokeColor = outfitColor(0.55, 0.30, 0.08, 0.35)
        detailB.lineWidth = 1
        detailB.lineCap = .round
        detailB.path = strands
        // Cream ruff: scalloped puffs round the face opening,
        // deepest over the brow; narrow blaze up the forehead.
        let ruff = CGMutablePath()
        for i in 0..<15 {
            let a = Double.pi * (0.06 + 0.88 * Double(i) / 14)
            let x = baseX + cos(a) * hw * 0.94
            let y = domeY - r * 0.30 + sin(a) * r * 0.62 * squashY
            ruff.addPath(ellipse(PetPoint(x: x, y: y),
                                 r * 0.15, r * 0.13))
        }
        let blaze = CGMutablePath()
        blaze.move(to: pt(PetPoint(x: baseX - r * 0.035,
                                   y: domeY + r * 0.58 * squashY)))
        blaze.addQuadCurve(
            to: pt(PetPoint(x: baseX + r * 0.035,
                            y: domeY + r * 0.58 * squashY)),
            control: pt(PetPoint(x: baseX,
                                 y: domeY + r * 0.64 * squashY)))
        blaze.addCurve(
            to: pt(PetPoint(x: baseX + r * 0.15 * squeeze,
                            y: domeY - r * 0.18)),
            control1: pt(PetPoint(x: baseX + r * 0.06,
                                  y: domeY + r * 0.30)),
            control2: pt(PetPoint(x: baseX + r * 0.08,
                                  y: domeY + r * 0.02)))
        blaze.addLine(to: pt(PetPoint(x: baseX - r * 0.15 * squeeze,
                                      y: domeY - r * 0.18)))
        blaze.addCurve(
            to: pt(PetPoint(x: baseX - r * 0.035,
                            y: domeY + r * 0.58 * squashY)),
            control1: pt(PetPoint(x: baseX - r * 0.08,
                                  y: domeY + r * 0.02)),
            control2: pt(PetPoint(x: baseX - r * 0.06,
                                  y: domeY + r * 0.30)))
        blaze.closeSubpath()
        ruff.addPath(blaze)
        bell.fillColor = cream
        bell.path = ruff
        // Stitch seam where hood meets lining.
        let seam = CGMutablePath()
        seam.addArc(center: pt(PetPoint(x: baseX,
                                        y: domeY - r * 0.28)),
                    radius: hw * 1.02,
                    startAngle: .pi * 0.12, endAngle: .pi * 0.88,
                    clockwise: false)
        scarfStripe.strokeColor = outfitColor(0.45, 0.24, 0.06, 0.55)
        scarfStripe.lineWidth = 1.1
        scarfStripe.lineDashPattern = [3, 2.5]
        scarfStripe.path = seam
        // Rosy plush cheeks.
        let cheeks = CGMutablePath()
        for side in [-1.0, 1.0] {
            cheeks.addPath(ellipse(
                PetPoint(x: baseX + side * r * 0.62 * squeeze,
                         y: c.y - r * 0.34 * squashY),
                r * 0.16, r * 0.09))
        }
        detailC.fillColor = outfitColor(1, 0.60, 0.68, 0.55)
        detailC.shadowColor = outfitColor(1, 0.55, 0.65)
        detailC.shadowRadius = 3
        detailC.shadowOpacity = 0.7
        detailC.path = cheeks
        // Tongue out when pleased / trotting (Tako).
        if (mood.isHappy || isCrawling), !isSleeping {
            let m = PetPoint(x: baseX, y: c.y - r * 0.34 * squashY)
            let hang = r * (0.34 + 0.03 * sin(clock * 14))
            let tongue = CGMutablePath()
            tongue.move(to: pt(m + PetPoint(x: -r * 0.13, y: 0)))
            tongue.addLine(to: pt(m + PetPoint(x: -r * 0.13,
                                               y: -hang + r * 0.10)))
            tongue.addCurve(
                to: pt(m + PetPoint(x: r * 0.13,
                                    y: -hang + r * 0.10)),
                control1: pt(m + PetPoint(x: -r * 0.13, y: -hang)),
                control2: pt(m + PetPoint(x: r * 0.13, y: -hang)))
            tongue.addLine(to: pt(m + PetPoint(x: r * 0.13, y: 0)))
            tongue.closeSubpath()
            tongue.move(to: pt(m + PetPoint(x: 0, y: -r * 0.04)))
            tongue.addLine(to: pt(m + PetPoint(x: 0,
                                               y: -hang + r * 0.08)))
            tongueLayer.fillColor = outfitColor(0.94, 0.46, 0.54)
            tongueLayer.strokeColor = outfitColor(0.78, 0.30, 0.39)
            tongueLayer.lineWidth = 1
            tongueLayer.path = tongue
        }
    }

    /// Santa after Tako's Christmas.swift: velvet hat on a
    /// bent spine (sheen outside the bend, shade + creases
    /// inside), fur-puff brim/pom, gold bell swinging under
    /// the pom, knitted scarf with knot and two lagging
    /// fringed tails, fairy lights on a wire twinkling (or
    /// chasing while it works), snow settling while asleep.
    private func drawSanta(baseX: Double, domeY: Double,
                           squeeze: Double, squashY: Double,
                           tilt: Double, elapsed: Double) {
        let c = center, r = radius
        let red = outfitColor(0.84, 0.12, 0.14)
        let redBright = outfitColor(0.93, 0.25, 0.27)
        let redDeep = outfitColor(0.55, 0.05, 0.09)
        let cream = outfitColor(1, 0.97, 0.91)
        let green = outfitColor(0.10, 0.47, 0.29)
        let gold = outfitColor(1, 0.77, 0.20)
        // Entrance: the hat drops on from above, then settles.
        let drop = (1 - PetOutfitEntrance.popIn(elapsed: elapsed,
                                                at: 0.05)) * r * 1.1
        let hatY = domeY + drop
        let swing = hatSwing + tilt * 0.6
        // Bent spine: up out of the brim, flopping to the left.
        // Bend flops the tip sideways/down; swing lags it
        // behind body motion (separate springs, Tako).
        let tip = PetPoint(
            x: baseX - r * (0.18 + 0.72 * santaBend) * squeeze
                + sin(swing) * r * 0.55,
            y: hatY + r * (1.28 - 0.42 * santaBend) * squashY)
        let spineBase = PetPoint(x: baseX + r * 0.08, y: hatY)
        func spine(_ t: Double) -> (p: PetPoint, w: Double) {
            let u = 1 - t
            let c1 = spineBase + PetPoint(x: 0, y: r * 0.72)
            let c2 = tip + PetPoint(x: r * 0.42, y: r * 0.10)
            let p = spineBase * (u * u * u) + c1 * (3 * u * u * t)
                + c2 * (3 * u * t * t) + tip * (t * t * t)
            return (p, r * (0.05 + 0.80 * pow(u, 1.15)) * squeeze)
        }
        func band(_ from: Double, _ to: Double,
                  _ inner: Double, _ outer: Double) -> CGPath {
            var left: [CGPoint] = [], right: [CGPoint] = []
            for i in 0...12 {
                let t = from + (to - from) * Double(i) / 12
                let (p, w) = spine(t)
                let (q, _) = spine(min(1, t + 0.02))
                let d = (q - p).unit
                let n = PetPoint(x: -d.y, y: d.x)
                left.append(pt(p + n * (w * inner)))
                right.append(pt(p + n * (w * outer)))
            }
            let path = CGMutablePath()
            path.addLines(between: left + right.reversed())
            path.closeSubpath()
            return path
        }
        hatCone.fillColor = red
        hatCone.strokeColor = redDeep
        hatCone.lineWidth = 1
        hatCone.lineJoin = .round
        hatCone.path = band(0, 1, -1, 1)
        detailA.fillColor = redBright.copy(alpha: 0.55)
        detailA.path = band(0.06, 0.62, 0.25, 0.72)
        detailB.fillColor = redDeep.copy(alpha: 0.45)
        let creases = CGMutablePath()
        creases.addPath(band(0.04, 0.96, -1.0, -0.45))
        creases.addPath(band(0.44, 0.68, -0.98, -0.55))
        detailB.path = creases
        // Fur brim: overlapping puffs, shaded underneath.
        let brim = CGMutablePath(), brimShade = CGMutablePath()
        for i in 0...8 {
            let f = Double(i) / 8 - 0.5
            let x = baseX + f * r * 1.72 * squeeze
            let y = hatY + r * (0.10 - abs(f) * 0.16)
            let pr = r * (i % 2 == 0 ? 0.20 : 0.17)
            brim.addPath(ellipse(PetPoint(x: x, y: y), pr, pr * 0.9))
            brimShade.addPath(ellipse(
                PetPoint(x: x, y: y - pr * 0.45), pr * 0.9, pr * 0.5))
        }
        hatBrim.fillColor = cream
        hatBrim.path = brim
        scarfStripe.fillColor = outfitColor(0.78, 0.80, 0.88, 0.65)
        scarfStripe.path = brimShade
        // Pompom puffs at the tip.
        let pom = CGMutablePath()
        pom.addPath(ellipse(tip, r * 0.17, r * 0.17))
        for k in 0..<7 {
            let a = Double(k) / 7 * 2 * .pi + 0.3
            pom.addPath(ellipse(
                tip + PetPoint(x: cos(a), y: sin(a)) * (r * 0.11),
                r * 0.11, r * 0.11))
        }
        hatPom.fillColor = cream
        hatPom.path = pom
        // Gold bell hanging under the pom, swinging on its own
        // spring (hatSwing), with slot, clapper dot and shine.
        let bellAt = tip + PetPoint(
            x: sin(bellSwing) * r * 0.34,
            y: -r * (0.30 - 0.05 * cos(bellSwing)))
        let bs = r * 0.24
        let bellPath = CGMutablePath()
        bellPath.move(to: pt(bellAt + PetPoint(x: 0, y: bs * 0.5)))
        bellPath.addCurve(
            to: pt(bellAt + PetPoint(x: bs * 0.55, y: -bs * 0.35)),
            control1: pt(bellAt + PetPoint(x: bs * 0.38, y: bs * 0.5)),
            control2: pt(bellAt + PetPoint(x: bs * 0.5, y: bs * 0.05)))
        bellPath.addQuadCurve(
            to: pt(bellAt + PetPoint(x: bs * 0.68, y: -bs * 0.62)),
            control: pt(bellAt + PetPoint(x: bs * 0.62, y: -bs * 0.55)))
        bellPath.addLine(to: pt(bellAt + PetPoint(x: -bs * 0.68,
                                                  y: -bs * 0.62)))
        bellPath.addQuadCurve(
            to: pt(bellAt + PetPoint(x: -bs * 0.55, y: -bs * 0.35)),
            control: pt(bellAt + PetPoint(x: -bs * 0.62, y: -bs * 0.55)))
        bellPath.addCurve(
            to: pt(bellAt + PetPoint(x: 0, y: bs * 0.5)),
            control1: pt(bellAt + PetPoint(x: -bs * 0.5, y: bs * 0.05)),
            control2: pt(bellAt + PetPoint(x: -bs * 0.38, y: bs * 0.5)))
        bellPath.closeSubpath()
        bell.fillColor = gold
        bell.strokeColor = outfitColor(0.58, 0.36, 0.04)
        bell.lineWidth = 0.8
        bell.path = bellPath
        let bellMark = CGMutablePath()
        bellMark.move(to: pt(bellAt + PetPoint(x: -bs * 0.4,
                                               y: -bs * 0.42)))
        bellMark.addLine(to: pt(bellAt + PetPoint(x: bs * 0.4,
                                                  y: -bs * 0.42)))
        bellMark.addPath(ellipse(
            bellAt + PetPoint(x: 0, y: -bs * 0.72),
            bs * 0.14, bs * 0.14))
        detailC.strokeColor = outfitColor(0.45, 0.26, 0.02)
        detailC.lineWidth = 1.4
        detailC.lineCap = .round
        detailC.fillColor = outfitColor(0.45, 0.26, 0.02)
        detailC.path = bellMark
        // Knitted scarf: band low on the head, knot to one
        // side, two tails lagging behind the swing, cream
        // stripes and fringe.
        let neckY = c.y - r * 0.72 * squashY
        let bandW = r * 0.86 * squeeze
        scarf.fillColor = green
        scarf.path = ellipse(PetPoint(x: baseX, y: neckY),
                             bandW, r * 0.20)
        let ribs = CGMutablePath()
        for i in 0...16 {
            let f = Double(i) / 16 - 0.5
            let x = baseX + f * bandW * 1.9
            ribs.move(to: pt(PetPoint(x: x, y: neckY + r * 0.13)))
            ribs.addLine(to: pt(PetPoint(x: x + 1,
                                         y: neckY - r * 0.13)))
        }
        earInnerL.strokeColor = outfitColor(0.03, 0.25, 0.13, 0.55)
        earInnerL.lineWidth = 1.2
        earInnerL.path = ribs
        let knot = PetPoint(x: baseX + bandW * 0.55, y: neckY)
        let lag = scarfSwing * r * 0.85
            - leanCurrent.x * r * 0.4 + sin(clock * 2.2) * 1.4
        let tails = CGMutablePath()
        let fringe = CGMutablePath()
        let stripes = CGMutablePath()
        for (dx, len, wid) in [(0.0, 0.78, 0.20), (0.30, 0.58, 0.17)]
            as [(Double, Double, Double)] {
            let root = knot + PetPoint(x: dx * r * squeeze,
                                       y: -r * 0.06)
            let tipT = root + PetPoint(x: lag + dx * r * 0.4,
                                       y: -len * r * squashY)
            let w = wid * r
            tails.move(to: pt(root + PetPoint(x: -w, y: 0)))
            tails.addQuadCurve(
                to: pt(tipT + PetPoint(x: -w * 0.9, y: 0)),
                control: pt(PetPoint(x: root.x - w + lag * 0.4,
                                     y: (root.y + tipT.y) / 2)))
            tails.addLine(to: pt(tipT + PetPoint(x: w * 0.9, y: 0)))
            tails.addQuadCurve(
                to: pt(root + PetPoint(x: w, y: 0)),
                control: pt(PetPoint(x: root.x + w + lag * 0.4,
                                     y: (root.y + tipT.y) / 2)))
            tails.closeSubpath()
            for at in [0.55, 0.75] {
                let y = root.y + (tipT.y - root.y) * at
                let x = root.x + (tipT.x - root.x) * at
                stripes.addRect(CGRect(x: x - w * 0.92, y: y,
                                       width: w * 1.84,
                                       height: r * 0.07))
            }
            for k in 0..<4 {
                let fx = tipT.x + (Double(k) - 1.5) * w * 0.5
                fringe.move(to: pt(PetPoint(x: fx, y: tipT.y)))
                fringe.addLine(to: pt(PetPoint(
                    x: fx + sin(clock * 3 + Double(k)) * 1.2,
                    y: tipT.y - r * 0.12)))
            }
        }
        scarfTail.fillColor = green
        scarfTail.path = tails
        apronMark.fillColor = cream
        apronMark.path = stripes
        apron.strokeColor = cream
        apron.lineWidth = 1.6
        apron.lineCap = .round
        apron.path = fringe
        // Rosy cold cheeks.
        let cheeks = CGMutablePath()
        for side in [-1.0, 1.0] {
            cheeks.addPath(ellipse(
                PetPoint(x: baseX + side * r * 0.64 * squeeze,
                         y: c.y - r * 0.14 * squashY),
                r * 0.17, r * 0.10))
        }
        earInnerR.fillColor = outfitColor(1, 0.45, 0.50, 0.55)
        earInnerR.shadowColor = outfitColor(1, 0.40, 0.48)
        earInnerR.shadowRadius = 3
        earInnerR.shadowOpacity = 0.8
        earInnerR.path = cheeks
        // Fairy lights on a wire: nestled in the brim, wound
        // round the scarf. Twinkle at rest, chase while
        // working (watching/recording), still when asleep.
        let bulbColors = [outfitColor(1, 0.30, 0.28),
                          outfitColor(1, 0.80, 0.24),
                          outfitColor(0.27, 0.88, 0.47),
                          outfitColor(0.38, 0.67, 1)]
        var bulbPoints: [PetPoint] = []
        for k in 0..<7 {
            let f = Double(k) / 6 - 0.5
            bulbPoints.append(PetPoint(
                x: baseX + f * r * 1.66 * squeeze,
                y: hatY + r * (0.16 - abs(f) * 0.18)))
        }
        for k in 0..<5 {
            let f = Double(k) / 4 - 0.5
            bulbPoints.append(PetPoint(
                x: baseX + f * bandW * 1.8,
                y: neckY + sin(f * .pi) * r * 0.06))
        }
        let wire = CGMutablePath()
        for (i, p) in bulbPoints.enumerated() {
            if i == 0 || i == 7 {
                wire.move(to: pt(p))
            } else {
                let prev = bulbPoints[i - 1]
                wire.addQuadCurve(
                    to: pt(p),
                    control: pt(PetPoint(
                        x: (prev.x + p.x) / 2,
                        y: min(prev.y, p.y) - r * 0.07)))
            }
        }
        earL.strokeColor = outfitColor(0.16, 0.50, 0.28, 0.9)
        earL.lineWidth = 1.1
        earL.path = wire
        let working = state.isWatching || state.isRecording
        let bulbPaths = (0..<4).map { _ in CGMutablePath() }
        for (i, p) in bulbPoints.enumerated() {
            bulbPaths[i % 4].addPath(ellipse(p, 2.6, 3.1))
            bulbPaths[i % 4].addPath(ellipse(
                p + PetPoint(x: -0.8, y: 1.0), 0.8, 0.8))
        }
        for (index, layer) in lightLayers.enumerated() {
            layer.fillColor = bulbColors[index]
            layer.shadowColor = bulbColors[index]
            layer.shadowRadius = 4
            layer.shadowOpacity = 0.95
            layer.path = bulbPaths[index]
            if isSleeping {
                layer.opacity = 0.35
            } else if working {
                let chase = sin(clock * 9 - Double(index) * 1.57)
                layer.opacity = Float(0.45 + 0.55 * max(0, chase))
            } else {
                layer.opacity = Float(0.65 + 0.35 * sin(
                    clock * 5 + Double(index) * 1.7))
            }
        }
        // Asleep: snow falls round it and settles on the hat;
        // the entrance throws a puff of stars and snow.
        let particles = CGMutablePath()
        if isSleeping {
            for i in 0..<22 {
                let seed = Double(i) * 37.7
                let x = c.x + sin(seed) * r * 1.5
                let fall = (clock * (9 + Double(i % 5) * 2)
                            + seed * 3)
                    .truncatingRemainder(dividingBy: r * 3.4)
                let y = domeY + r * 1.5 - fall
                particles.addPath(ellipse(
                    PetPoint(x: x + sin(clock + seed) * 3, y: y),
                    1.6, 1.6))
            }
            // Settled cap along brim and pom.
            for i in 0...7 {
                let f = Double(i) / 7 - 0.5
                particles.addPath(ellipse(
                    PetPoint(x: baseX + f * r * 1.6 * squeeze,
                             y: hatY + r * (0.26 - abs(f) * 0.14)),
                    r * 0.13, r * 0.07))
            }
            particles.addPath(ellipse(
                tip + PetPoint(x: 0, y: r * 0.18),
                r * 0.14, r * 0.08))
            particleLayer.fillColor = outfitColor(0.99, 1, 1, 0.95)
            particleLayer.path = particles
        } else if elapsed < 1.4 {
            // Star/snow puff from the pom as the hat lands.
            let u = petClamp((elapsed - 0.4) / 0.9, 0, 1)
            if u > 0 {
                for i in 0..<12 {
                    let a = Double(i) / 12 * 2 * .pi
                    let dist = u * r * (0.7 + Double(i % 3) * 0.25)
                    let p = tip + PetPoint(
                        x: cos(a) * dist,
                        y: sin(a) * dist - u * u * r * 0.4)
                    let s = r * 0.09 * (1 - u * 0.6)
                    particles.move(to: pt(p + PetPoint(x: 0, y: s)))
                    particles.addLine(to: pt(p + PetPoint(
                        x: s * 0.3, y: s * 0.3)))
                    particles.addLine(to: pt(p + PetPoint(x: s, y: 0)))
                    particles.addLine(to: pt(p + PetPoint(
                        x: s * 0.3, y: -s * 0.3)))
                    particles.addLine(to: pt(p + PetPoint(x: 0, y: -s)))
                    particles.addLine(to: pt(p + PetPoint(
                        x: -s * 0.3, y: -s * 0.3)))
                    particles.addLine(to: pt(p + PetPoint(x: -s, y: 0)))
                    particles.addLine(to: pt(p + PetPoint(
                        x: -s * 0.3, y: s * 0.3)))
                    particles.closeSubpath()
                }
                particleLayer.fillColor = outfitColor(
                    1, 0.92, 0.60, 0.95 * (1 - u))
                particleLayer.path = particles
            }
        }
    }

    /// Whale girl after Tako's Whale.swift: black forked tail
    /// low on her back, lifting/wagging by mood; white lace
    /// apron low on her front with the little blue whale;
    /// pink blush strokes; spout when pleased; hearts when
    /// stroked, bubbles while thinking/asleep.
    private func drawWhale(baseX: Double, domeY: Double,
                           squeeze: Double, squashY: Double,
                           tilt: Double, elapsed: Double) {
        let c = center, r = radius
        let black = outfitColor(0.055, 0.055, 0.09)
        // Tail: springs out at 0.7 s, root tucked behind the
        // goo, fluke forked with a notch; seen from the front
        // it peeks round the side opposite the face turn.
        let tailIn = PetOutfitEntrance.popIn(
            elapsed: elapsed, at: PetOutfitEntrance.whaleTailAt)
        if tailIn > 0.02 {
            let side: Double = turn > 0.08 ? -1 : 1
            let wag = sin(wagPhase) * r * 0.14
                * (0.4 + abs(tailLift))
            let liftY = tailLift * r * 0.55
            let rootTop = PetPoint(x: c.x + side * r * 0.50,
                                   y: c.y - r * 0.18 * squashY)
            let rootBottom = PetPoint(x: c.x + side * r * 0.60,
                                      y: c.y - r * 0.74 * squashY)
            let stem = PetPoint(
                x: c.x + side * r * (0.55 + 0.72 * tailIn),
                y: c.y - r * 0.52 * squashY + liftY + wag)
            let flukeTop = PetPoint(
                x: c.x + side * r * (0.55 + 1.30 * tailIn),
                y: stem.y + r * 0.82 * tailIn)
            let notch = PetPoint(
                x: c.x + side * r * (0.55 + 0.86 * tailIn),
                y: stem.y)
            let flukeBottom = PetPoint(
                x: c.x + side * r * (0.55 + 1.30 * tailIn),
                y: stem.y - r * 0.82 * tailIn)
            let tail = CGMutablePath()
            tail.move(to: pt(rootTop))
            tail.addCurve(to: pt(flukeTop),
                          control1: pt(stem + PetPoint(
                              x: 0, y: r * 0.38)),
                          control2: pt(PetPoint(
                              x: flukeTop.x - side * r * 0.30,
                              y: flukeTop.y - r * 0.10)))
            tail.addQuadCurve(
                to: pt(notch),
                control: pt(PetPoint(
                    x: stem.x + side * r * 0.52,
                    y: stem.y + r * 0.22)))
            tail.addQuadCurve(
                to: pt(flukeBottom),
                control: pt(PetPoint(
                    x: stem.x + side * r * 0.52,
                    y: stem.y - r * 0.22)))
            tail.addCurve(to: pt(rootBottom),
                          control1: pt(PetPoint(
                              x: flukeBottom.x - side * r * 0.30,
                              y: flukeBottom.y + r * 0.10)),
                          control2: pt(stem + PetPoint(
                              x: 0, y: -r * 0.38)))
            tail.closeSubpath()
            outfitBack.fillColor = black
            outfitBack.path = tail
            // Pale rim light along the fluke's top edge.
            let rim = CGMutablePath()
            rim.move(to: pt(stem + PetPoint(x: 0, y: r * 0.30)))
            rim.addQuadCurve(
                to: pt(flukeTop - PetPoint(x: side * r * 0.06,
                                           y: r * 0.08)),
                control: pt(PetPoint(
                    x: (stem.x + flukeTop.x) / 2,
                    y: flukeTop.y - r * 0.16)))
            detailA.strokeColor = outfitColor(0.75, 0.85, 1, 0.55)
            detailA.lineWidth = 1.6
            detailA.lineCap = .round
            detailA.path = rim
        }
        // Apron: pops on at 0.35 s from its middle, lace
        // scallops round the hem, straps over the shoulders,
        // little blue whale with eye and spout dots.
        let apronIn = PetOutfitEntrance.popIn(
            elapsed: elapsed, at: PetOutfitEntrance.whaleApronAt)
        if apronIn > 0.02, !mood.isPuddle {
            let ac = PetPoint(x: baseX, y: c.y - r * 0.92 * squashY)
            let aw = r * 0.84 * squeeze * apronIn
            let ah = r * 0.47 * squashY * apronIn
            let bib = CGMutablePath()
            bib.addPath(ellipse(ac, aw, ah))
            for k in 0..<9 {
                let f = Double(k) / 8 - 0.5
                bib.addPath(ellipse(
                    PetPoint(x: ac.x + f * aw * 1.9,
                             y: ac.y - ah + abs(f) * ah * 0.9),
                    r * 0.10 * apronIn, r * 0.10 * apronIn))
            }
            // Shoulder straps.
            for side in [-1.0, 1.0] {
                bib.move(to: pt(PetPoint(
                    x: ac.x + side * aw * 0.72, y: ac.y + ah * 0.55)))
                bib.addQuadCurve(
                    to: pt(PetPoint(
                        x: ac.x + side * aw * 0.95,
                        y: ac.y + ah * 2.1)),
                    control: pt(PetPoint(
                        x: ac.x + side * aw * 1.05,
                        y: ac.y + ah * 1.3)))
                bib.addLine(to: pt(PetPoint(
                    x: ac.x + side * aw * 0.62,
                    y: ac.y + ah * 2.1)))
                bib.addQuadCurve(
                    to: pt(PetPoint(
                        x: ac.x + side * aw * 0.45,
                        y: ac.y + ah * 0.55)),
                    control: pt(PetPoint(
                        x: ac.x + side * aw * 0.72,
                        y: ac.y + ah * 1.3)))
                bib.closeSubpath()
            }
            apron.fillColor = outfitColor(1, 1, 1, 0.97)
            apron.strokeColor = outfitColor(0.72, 0.80, 0.92, 0.9)
            apron.lineWidth = 1
            apron.path = bib
            // Lace dots along the hem.
            let lace = CGMutablePath()
            for k in 0..<11 {
                let f = Double(k) / 10 - 0.5
                lace.addPath(ellipse(
                    PetPoint(x: ac.x + f * aw * 1.85,
                             y: ac.y - ah * 0.92 + abs(f) * ah * 0.8),
                    1.3, 1.3))
            }
            detailB.fillColor = outfitColor(0.55, 0.75, 0.98, 0.9)
            detailB.path = lace
            // The little blue whale.
            let mark = CGMutablePath()
            let mw = r * 0.26 * squeeze * apronIn
            let mh = r * 0.17 * apronIn
            mark.addPath(ellipse(ac, mw, mh))
            mark.move(to: pt(ac + PetPoint(x: mw * 0.85, y: mh * 0.2)))
            mark.addLine(to: pt(ac + PetPoint(x: mw * 1.55,
                                              y: mh * 1.05)))
            mark.addLine(to: pt(ac + PetPoint(x: mw * 1.30, y: 0)))
            mark.addLine(to: pt(ac + PetPoint(x: mw * 1.55,
                                              y: -mh * 1.05)))
            mark.closeSubpath()
            apronMark.fillColor = outfitColor(0.25, 0.55, 0.95)
            apronMark.path = mark
            let eye = CGMutablePath()
            eye.addPath(ellipse(
                ac + PetPoint(x: -mw * 0.45, y: mh * 0.25),
                1.6, 1.6))
            for (dx, dy) in [(-0.2, 1.5), (0.15, 1.9), (0.5, 1.5)]
                as [(Double, Double)] {
                eye.addPath(ellipse(
                    ac + PetPoint(x: dx * mw, y: dy * mh),
                    1.4, 1.9))
            }
            detailC.fillColor = outfitColor(0.08, 0.16, 0.38)
            detailC.path = eye
        }
        // Pink blush strokes with a glow (Tako whale cheeks).
        let petted = state.isHovered && !isDragged
        let blush = CGMutablePath(), glow = CGMutablePath()
        for side in [-1.0, 1.0] {
            for dx in [0.55, 0.69] {
                let p = PetPoint(
                    x: baseX + side * dx * r * squeeze,
                    y: c.y - r * 0.10 * squashY)
                blush.move(to: pt(p + PetPoint(x: -r * 0.03,
                                               y: r * 0.035)))
                blush.addLine(to: pt(p + PetPoint(x: r * 0.03,
                                                  y: -r * 0.035)))
            }
            glow.addPath(ellipse(
                PetPoint(x: baseX + side * r * 0.62 * squeeze,
                         y: c.y - r * 0.10 * squashY),
                r * 0.18, r * 0.10))
        }
        earInnerL.strokeColor = outfitColor(
            0.95, 0.60, 0.59, petted ? 1 : 0.85)
        earInnerL.lineWidth = r * 0.062
        earInnerL.lineCap = .round
        earInnerL.shadowColor = outfitColor(1, 0.45, 0.45)
        earInnerL.shadowRadius = 2.5
        earInnerL.shadowOpacity = 0.5
        earInnerL.path = blush
        earInnerR.fillColor = outfitColor(0.97, 0.45, 0.50, 0.16)
        earInnerR.path = glow
        // Spout: separate arcing streams, not a solid column.
        // Droplets shoot up narrow from the crown, separate
        // into lanes, arc under gravity and fall back round
        // her head; a thin central jet ties them together.
        let height = PetOutfitEntrance.spoutHeight(
            elapsed: clock - spoutAt, power: spoutPower)
        if height > 0.01, !mood.isPuddle, !isSleeping {
            let base = PetPoint(x: baseX, y: domeY + r * 0.30)
            let power = 0.55 + 0.45 * spoutPower
            let sway = sin(clock * 7) * 0.035
            let streams = CGMutablePath()
            let drops = CGMutablePath()
            for lane in -2...2 {
                var prev: PetPoint?
                for step in 0...10 {
                    let phase = Double(step) / 10
                    guard let d = PetWhaleWater.spoutDrop(
                        lane: lane, phase: phase,
                        height: height * power) else { continue }
                    let p = PetPoint(
                        x: base.x + (d.x + sway * phase) * r,
                        y: base.y + d.y * r * 1.35)
                    if phase < 0.55 {
                        if let prev {
                            streams.move(to: pt(prev))
                            streams.addLine(to: pt(p))
                        }
                        prev = p
                    }
                    if step % 2 == 0 || phase > 0.6 {
                        drops.addPath(ellipse(
                            p, r * d.r * 0.8, r * d.r * 1.35))
                    }
                }
            }
            // Crown foam where the jet leaves her head.
            drops.addPath(ellipse(base, r * 0.16, r * 0.07))
            spout.fillColor = nil
            spout.strokeColor = outfitColor(0.45, 0.85, 1, 0.75)
            spout.lineWidth = 2.4
            spout.lineCap = .round
            spout.opacity = Float(min(1, height * 2.5))
            spout.path = streams
            waterLayer.fillColor = outfitColor(0.55, 0.90, 1, 0.95)
            waterLayer.strokeColor = outfitColor(0.25, 0.65, 1, 0.85)
            waterLayer.lineWidth = 0.8
            waterLayer.opacity = Float(min(1, height * 2.5))
            waterLayer.path = drops
        }
        // Hearts when stroked; bubbles while thinking/asleep.
        let particles = CGMutablePath()
        if petted, !isSleeping {
            for i in 0..<3 {
                let u = (clock * 0.7 + Double(i) / 3)
                    .truncatingRemainder(dividingBy: 1)
                let p = PetPoint(
                    x: baseX + r * (0.85 + sin(u * 5) * 0.10),
                    y: c.y + r * (0.35 + u * 0.85))
                let s = r * 0.16 * (0.5 + u * 0.7)
                particles.move(to: pt(p + PetPoint(x: 0, y: -s)))
                particles.addCurve(
                    to: pt(p + PetPoint(x: -s, y: s * 0.35)),
                    control1: pt(p + PetPoint(x: -s * 0.4, y: -s * 0.2)),
                    control2: pt(p + PetPoint(x: -s * 1.1, y: s * 0.7)))
                particles.addCurve(
                    to: pt(p + PetPoint(x: 0, y: s * 0.55)),
                    control1: pt(p + PetPoint(x: -s * 0.55, y: s * 1.05)),
                    control2: pt(p + PetPoint(x: -s * 0.2, y: s * 0.75)))
                particles.addCurve(
                    to: pt(p + PetPoint(x: s, y: s * 0.35)),
                    control1: pt(p + PetPoint(x: s * 0.2, y: s * 0.75)),
                    control2: pt(p + PetPoint(x: s * 0.55, y: s * 1.05)))
                particles.addCurve(
                    to: pt(p + PetPoint(x: 0, y: -s)),
                    control1: pt(p + PetPoint(x: s * 1.1, y: s * 0.7)),
                    control2: pt(p + PetPoint(x: s * 0.4, y: -s * 0.2)))
                particles.closeSubpath()
            }
            particleLayer.fillColor = outfitColor(0.98, 0.45, 0.60, 0.9)
            particleLayer.path = particles
        } else if state.isThinking || isSleeping {
            for i in 0..<5 {
                let u = (clock * 0.35 + Double(i) / 5)
                    .truncatingRemainder(dividingBy: 1)
                let p = PetPoint(
                    x: baseX + sin(clock * 3 + Double(i) * 2.1)
                        * r * 0.22,
                    y: domeY + r * (0.45 + u * 1.15))
                let br = r * (0.06 + u * 0.10)
                particles.addPath(ellipse(p, br, br))
                particles.addPath(ellipse(
                    p + PetPoint(x: -br * 0.35, y: br * 0.35),
                    br * 0.32, br * 0.32))
            }
            particleLayer.strokeColor = outfitColor(
                0.55, 0.85, 1, 0.85)
            particleLayer.fillColor = outfitColor(
                0.70, 0.92, 1, 0.18)
            particleLayer.lineWidth = 1.2
            particleLayer.path = particles
        }
    }

    /// Festival outfits, each its own construction at the
    /// Tako outfits' fidelity bar (2026-12-24 cut):标志物,
    /// material shading, its own motion and entrance
    /// particles. Kept: Spring Festival, Lantern, Valentine,
    /// Children, Dragon Boat, Mid-Autumn, Halloween, Birthday.
    /// Deleted as not drawable this finely (or duplicative /
    /// solemn / weak-motif): flower crown, Qingming willow,
    /// labour cap, Qixi star crown, National Day cap,
    /// Thanksgiving feather — menu/settings/L10n/calendar
    /// cleaned with them.
    private func drawFestivalOutfit(
        _ outfit: PetOutfit, baseX: Double, domeY: Double,
        squeeze: Double, squashY: Double, tilt: Double,
        elapsed: Double) {
        let c = center, r = radius
        let pop = PetOutfitEntrance.popIn(elapsed: elapsed, at: 0)
        let sway = sin(clock * 2.4) * (isSleeping ? 0.4 : 1.4)
        func heartPath(_ p: PetPoint, _ s: Double) -> CGPath {
            let path = CGMutablePath()
            path.move(to: pt(p + PetPoint(x: 0, y: -s)))
            path.addCurve(
                to: pt(p + PetPoint(x: -s, y: s * 0.35)),
                control1: pt(p + PetPoint(x: -s * 0.4, y: -s * 0.2)),
                control2: pt(p + PetPoint(x: -s * 1.1, y: s * 0.7)))
            path.addCurve(
                to: pt(p + PetPoint(x: 0, y: s * 0.55)),
                control1: pt(p + PetPoint(x: -s * 0.55, y: s * 1.05)),
                control2: pt(p + PetPoint(x: -s * 0.2, y: s * 0.75)))
            path.addCurve(
                to: pt(p + PetPoint(x: s, y: s * 0.35)),
                control1: pt(p + PetPoint(x: s * 0.2, y: s * 0.75)),
                control2: pt(p + PetPoint(x: s * 0.55, y: s * 1.05)))
            path.addCurve(
                to: pt(p + PetPoint(x: 0, y: -s)),
                control1: pt(p + PetPoint(x: s * 1.1, y: s * 0.7)),
                control2: pt(p + PetPoint(x: s * 0.4, y: -s * 0.2)))
            path.closeSubpath()
            return path
        }
        func starPath(_ p: PetPoint, _ rad: Double,
                      _ rot: Double = 0) -> CGPath {
            let path = CGMutablePath()
            for i in 0..<10 {
                let a = Double.pi / 2 + rot
                    + Double(i) * Double.pi / 5
                let rr = i % 2 == 0 ? rad : rad * 0.45
                let q = PetPoint(x: p.x + cos(a) * rr,
                                 y: p.y + sin(a) * rr)
                if i == 0 { path.move(to: pt(q)) }
                else { path.addLine(to: pt(q)) }
            }
            path.closeSubpath()
            return path
        }
        func capDome(_ fill: CGColor, _ hw: Double,
                     _ height: Double) {
            let cap = CGMutablePath()
            cap.move(to: pt(PetPoint(x: baseX - hw,
                                     y: domeY - r * 0.10)))
            cap.addQuadCurve(
                to: pt(PetPoint(x: baseX + hw,
                                y: domeY - r * 0.10)),
                control: pt(PetPoint(
                    x: baseX + sin(tilt) * r * 0.4,
                    y: domeY + height * pop)))
            cap.addQuadCurve(
                to: pt(PetPoint(x: baseX - hw,
                                y: domeY - r * 0.10)),
                control: pt(PetPoint(x: baseX,
                                     y: domeY + r * 0.16)))
            cap.closeSubpath()
            hood.fillColor = fill
            hood.path = cap
        }
        func confetti(colors: [CGColor], count: Int = 16) {
            guard elapsed < 1.2 else { return }
            let paths = (0..<2).map { _ in CGMutablePath() }
            for i in 0..<count {
                let seed = Double(i) * 47.3
                let u = petClamp(elapsed / 1.1, 0, 1)
                let x = c.x + sin(seed) * r * 1.5
                    + sin(clock * 6 + seed) * 3
                let y = domeY + r * 1.35 - u * r * 2.6
                    + cos(seed * 2) * r * 0.3
                let s = 2.6
                let a = clock * 5 + seed
                let p = PetPoint(x: x, y: y)
                paths[i % 2].move(
                    to: pt(p + PetPoint(x: cos(a) * s,
                                        y: sin(a) * s)))
                paths[i % 2].addLine(
                    to: pt(p + PetPoint(x: -sin(a) * s * 0.5,
                                        y: cos(a) * s * 0.5)))
                paths[i % 2].addLine(
                    to: pt(p + PetPoint(x: -cos(a) * s,
                                        y: -sin(a) * s)))
                paths[i % 2].addLine(
                    to: pt(p + PetPoint(x: sin(a) * s * 0.5,
                                        y: -cos(a) * s * 0.5)))
                paths[i % 2].closeSubpath()
            }
            // Two spare front layers, never the light layers:
            // birthday flames / pinwheel blades own those.
            for (i, layer) in [particleLayer, tongueLayer]
                .enumerated() where i < colors.count {
                layer.fillColor = colors[i]
                layer.opacity = Float(1 - petClamp(
                    (elapsed - 0.8) / 0.4, 0, 1))
                layer.path = paths[i]
            }
        }
        switch outfit {
        case .springFestival:
            // Tang hat: red dome, gold trim, two flapping side
            // wings, gold fu medallion, knot collar, a string
            // of firecrackers with entrance sparks, plum dots.
            let red = outfitColor(0.82, 0.10, 0.12)
            let gold = outfitColor(0.98, 0.78, 0.25)
            capDome(red, r * 0.86 * squeeze, r * 0.95 * squashY)
            let trim = CGMutablePath()
            trim.addPath(ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 0.88 * squeeze, r * 0.17))
            hatBrim.fillColor = gold
            hatBrim.path = trim
            let wings = CGMutablePath()
            for side in [-1.0, 1.0] {
                let flap = sin(clock * 3.2 + (side > 0 ? 0.6 : 0))
                    * (isSleeping ? 0.02 : 0.10)
                let root = PetPoint(
                    x: baseX + side * r * 0.80 * squeeze,
                    y: domeY + r * 0.28 * squashY)
                let tipW = root + PetPoint(
                    x: side * r * 0.52 * squeeze,
                    y: r * (0.30 + flap) * pop)
                wings.move(to: pt(root))
                wings.addQuadCurve(
                    to: pt(tipW),
                    control: pt(root + PetPoint(
                        x: side * r * 0.30, y: r * 0.34)))
                wings.addQuadCurve(
                    to: pt(root + PetPoint(x: 0, y: -r * 0.30)),
                    control: pt(tipW + PetPoint(
                        x: -side * r * 0.10, y: -r * 0.34)))
                wings.closeSubpath()
            }
            earL.fillColor = red
            earL.strokeColor = gold
            earL.lineWidth = 1.4
            earL.path = wings
            // Fu medallion: gold disc, red glyph.
            let med = PetPoint(x: baseX + sin(tilt) * r * 0.25,
                               y: domeY + r * 0.52 * squashY)
            bell.fillColor = gold
            bell.shadowColor = gold
            bell.shadowRadius = 4
            bell.shadowOpacity = 0.6
            bell.path = ellipse(med, r * 0.30 * pop, r * 0.30 * pop)
            outfitText.string = "福"
            outfitText.font = NSFont.boldSystemFont(
                ofSize: r * 0.42).fontName as CFString
            outfitText.fontSize = r * 0.42
            outfitText.foregroundColor = red
            outfitText.contentsScale = window?.backingScaleFactor ?? 2
            outfitText.frame = CGRect(
                x: med.x - r * 0.30, y: med.y - r * 0.30,
                width: r * 0.60, height: r * 0.60)
            outfitText.isHidden = pop < 0.3
            // Knot collar + plum blossom dots.
            scarf.fillColor = red
            scarf.path = ellipse(
                PetPoint(x: baseX, y: c.y - r * 0.74 * squashY),
                r * 0.80 * squeeze, r * 0.16)
            let plum = CGMutablePath()
            for (dx, dy) in [(-0.55, 0.30), (0.58, 0.22),
                             (-0.30, 0.62), (0.34, 0.66)]
                as [(Double, Double)] {
                let p = PetPoint(x: baseX + dx * r * squeeze,
                                 y: domeY + dy * r * squashY)
                for k in 0..<5 {
                    let a = Double(k) / 5 * 2 * .pi
                    plum.addPath(ellipse(
                        p + PetPoint(x: cos(a) * 2.6,
                                     y: sin(a) * 2.6), 2.2, 2.2))
                }
            }
            detailA.fillColor = outfitColor(0.99, 0.72, 0.80, 0.95)
            detailA.path = plum
            // Firecracker string hanging at one side.
            let crackers = CGMutablePath()
            let caps = CGMutablePath()
            let stringX = baseX + r * 1.02 * squeeze + sway
            for i in 0..<5 {
                let y = domeY + r * 0.30 - Double(i) * r * 0.30
                crackers.addRect(CGRect(
                    x: stringX - r * 0.10, y: y - r * 0.13,
                    width: r * 0.20, height: r * 0.26))
                caps.addRect(CGRect(
                    x: stringX - r * 0.10, y: y + r * 0.09,
                    width: r * 0.20, height: r * 0.045))
            }
            detailB.fillColor = outfitColor(0.88, 0.14, 0.12)
            detailB.path = crackers
            detailC.fillColor = gold
            detailC.path = caps
            confetti(colors: [red, gold,
                              outfitColor(0.99, 0.72, 0.80),
                              outfitColor(0.30, 0.80, 0.45)])
        case .lantern:
            // Two ribbed lanterns swinging at the sides, a
            // small glowing one on top, tassels, warm halo.
            let red = outfitColor(0.85, 0.16, 0.14)
            let gold = outfitColor(1, 0.82, 0.35)
            capDome(outfitColor(0.55, 0.08, 0.16),
                    r * 0.82 * squeeze, r * 0.80 * squashY)
            hatBrim.fillColor = gold
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 0.84 * squeeze, r * 0.15)
            for (side, layer, inner) in
                [(-1.0, earL, earInnerL), (1.0, earR, earInnerR)] {
                let swingA = sin(clock * 2.1
                                 + (side > 0 ? 1.2 : 0))
                    * (isSleeping ? 0.03 : 0.14)
                let anchor = PetPoint(
                    x: baseX + side * r * 0.78 * squeeze,
                    y: domeY + r * 0.42 * squashY)
                let lp = anchor + PetPoint(
                    x: sin(swingA) * r * 0.55 + side * r * 0.22,
                    y: -cos(swingA) * r * 0.55)
                let lw = r * 0.34 * pop, lh = r * 0.42 * pop
                let body = CGMutablePath()
                body.move(to: pt(anchor))
                body.addLine(to: pt(lp + PetPoint(x: 0, y: lh)))
                body.addPath(ellipse(lp, lw, lh))
                layer.fillColor = red
                layer.strokeColor = outfitColor(0.45, 0.05, 0.05)
                layer.lineWidth = 1
                layer.shadowColor = outfitColor(1, 0.55, 0.25)
                layer.shadowRadius = 3.5
                layer.shadowOpacity = isSleeping ? 0.25 : 0.45
                layer.path = body
                let ribs = CGMutablePath()
                for k in -2...2 {
                    let f = Double(k) / 2
                    ribs.move(to: pt(lp + PetPoint(
                        x: f * lw * 0.25, y: lh * 0.95)))
                    ribs.addQuadCurve(
                        to: pt(lp + PetPoint(
                            x: f * lw * 0.25, y: -lh * 0.95)),
                        control: pt(lp + PetPoint(
                            x: f * lw * 1.05, y: 0)))
                }
                // Gold caps + tassel strands.
                ribs.addRect(CGRect(x: lp.x - lw * 0.42,
                                    y: lp.y + lh * 0.92,
                                    width: lw * 0.84,
                                    height: r * 0.09))
                ribs.addRect(CGRect(x: lp.x - lw * 0.42,
                                    y: lp.y - lh * 0.92 - r * 0.09,
                                    width: lw * 0.84,
                                    height: r * 0.09))
                for k in -2...2 {
                    ribs.move(to: pt(PetPoint(
                        x: lp.x + Double(k) * 2.2,
                        y: lp.y - lh - r * 0.09)))
                    ribs.addLine(to: pt(PetPoint(
                        x: lp.x + Double(k) * 3.0 + sway,
                        y: lp.y - lh - r * 0.42)))
                }
                inner.strokeColor = gold
                inner.fillColor = gold
                inner.lineWidth = 1.2
                inner.path = ribs
            }
            // Top lantern, glowing.
            let top = PetPoint(x: baseX + sin(tilt) * r * 0.3,
                               y: domeY + r * 0.86 * squashY)
            bell.fillColor = outfitColor(1, 0.62, 0.22)
            bell.shadowColor = outfitColor(1, 0.62, 0.22)
            bell.shadowRadius = 4
            bell.shadowOpacity = isSleeping ? 0.3
                : Float(0.45 + 0.15 * sin(clock * 4))
            bell.path = ellipse(top, r * 0.30 * pop, r * 0.36 * pop)
            detailA.strokeColor = gold
            detailA.lineWidth = 1.3
            let topRibs = CGMutablePath()
            for k in -1...1 {
                topRibs.move(to: pt(top + PetPoint(
                    x: Double(k) * r * 0.08, y: r * 0.34 * pop)))
                topRibs.addQuadCurve(
                    to: pt(top + PetPoint(
                        x: Double(k) * r * 0.08,
                        y: -r * 0.34 * pop)),
                    control: pt(top + PetPoint(
                        x: Double(k) * r * 0.30 * pop, y: 0)))
            }
            detailA.path = topRibs
        case .valentine:
            // Pink hood, one big glossy heart on the dome,
            // bow at the neck, little hearts floating up.
            let pink = outfitColor(0.96, 0.45, 0.62)
            let deep = outfitColor(0.85, 0.12, 0.30)
            capDome(pink, r * 0.86 * squeeze, r * 0.88 * squashY)
            hatBrim.fillColor = outfitColor(1, 0.85, 0.90)
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 0.88 * squeeze, r * 0.16)
            let heartAt = PetPoint(
                x: baseX + sin(tilt) * r * 0.3,
                y: domeY + r * 0.72 * squashY
                    + sin(clock * 2.6) * (isSleeping ? 0.5 : 2))
            bell.fillColor = deep
            bell.shadowColor = deep
            bell.shadowRadius = 5
            bell.shadowOpacity = 0.55
            bell.path = heartPath(heartAt, r * 0.46 * pop)
            detailA.fillColor = outfitColor(1, 1, 1, 0.75)
            detailA.path = ellipse(
                heartAt + PetPoint(x: -r * 0.13, y: r * 0.16),
                r * 0.09, r * 0.13)
            // Bow at the neck.
            let bow = CGMutablePath()
            let bowAt = PetPoint(x: baseX,
                                 y: c.y - r * 0.72 * squashY)
            for side in [-1.0, 1.0] {
                bow.move(to: pt(bowAt))
                bow.addQuadCurve(
                    to: pt(bowAt + PetPoint(
                        x: side * r * 0.52 * squeeze,
                        y: r * 0.20)),
                    control: pt(bowAt + PetPoint(
                        x: side * r * 0.30, y: r * 0.30)))
                bow.addQuadCurve(
                    to: pt(bowAt + PetPoint(
                        x: side * r * 0.52 * squeeze,
                        y: -r * 0.20)),
                    control: pt(bowAt + PetPoint(
                        x: side * r * 0.34, y: -r * 0.26)))
                bow.closeSubpath()
            }
            bow.addPath(ellipse(bowAt, r * 0.13, r * 0.13))
            scarf.fillColor = deep
            scarf.path = bow
            // Floating hearts.
            if !isSleeping {
                let hearts = CGMutablePath()
                for i in 0..<5 {
                    let u = (clock * 0.28 + Double(i) / 5)
                        .truncatingRemainder(dividingBy: 1)
                    let p = PetPoint(
                        x: c.x + sin(Double(i) * 2.4 + u * 4)
                            * r * 1.15,
                        y: c.y + r * (0.2 + u * 1.7))
                    hearts.addPath(heartPath(
                        p, r * 0.13 * (1 - u * 0.4)))
                }
                particleLayer.fillColor = outfitColor(
                    0.98, 0.45, 0.62, 0.75)
                particleLayer.path = hearts
            }
            confetti(colors: [pink, deep,
                              outfitColor(1, 0.85, 0.90),
                              outfitColor(1, 1, 1)], count: 12)
        case .children:
            // Rainbow-striped cap, a spinning pinwheel on a
            // stick, star confetti on entrance.
            capDome(outfitColor(0.30, 0.70, 0.95),
                    r * 0.86 * squeeze, r * 0.88 * squashY)
            let stripes = CGMutablePath()
            for (i, col) in [outfitColor(0.95, 0.35, 0.35),
                             outfitColor(1, 0.80, 0.25),
                             outfitColor(0.35, 0.85, 0.55)]
                .enumerated() {
                let band = CGMutablePath()
                band.addArc(
                    center: pt(PetPoint(x: baseX,
                                        y: domeY - r * 0.10)),
                    radius: r * (0.62 - Double(i) * 0.17) * squeeze,
                    startAngle: .pi * 0.08, endAngle: .pi * 0.92,
                    clockwise: false)
                let layer = [detailA, detailB, detailC][i]
                layer.strokeColor = col
                layer.lineWidth = r * 0.13
                layer.lineCap = .round
                layer.path = band
                _ = stripes
            }
            hatBrim.fillColor = outfitColor(1, 0.80, 0.25)
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 0.88 * squeeze, r * 0.15)
            // Pinwheel: stick from the cap side, four blades.
            let hub = PetPoint(
                x: baseX + r * 0.98 * squeeze,
                y: domeY + r * 0.72 * squashY)
            let stick = CGMutablePath()
            stick.move(to: pt(PetPoint(
                x: baseX + r * 0.62 * squeeze,
                y: domeY + r * 0.05)))
            stick.addLine(to: pt(hub))
            earL.strokeColor = outfitColor(0.55, 0.36, 0.20)
            earL.lineWidth = 2.4
            earL.lineCap = .round
            earL.path = stick
            let bladeColors = [outfitColor(0.95, 0.35, 0.35),
                               outfitColor(1, 0.80, 0.25),
                               outfitColor(0.35, 0.85, 0.55),
                               outfitColor(0.40, 0.65, 1)]
            let spin = isSleeping ? clock * 0.6 : clock * 5.5
            for i in 0..<4 {
                let a = spin + Double(i) * .pi / 2
                let tipB = hub + PetPoint(x: cos(a), y: sin(a))
                    * (r * 0.52 * pop)
                let blade = CGMutablePath()
                blade.move(to: pt(hub))
                blade.addQuadCurve(
                    to: pt(tipB),
                    control: pt(hub + PetPoint(
                        x: cos(a + 0.55), y: sin(a + 0.55))
                        * (r * 0.34 * pop)))
                blade.addQuadCurve(
                    to: pt(hub),
                    control: pt(hub + PetPoint(
                        x: cos(a - 0.35), y: sin(a - 0.35))
                        * (r * 0.20 * pop)))
                blade.closeSubpath()
                let layer = lightLayers[i]
                layer.fillColor = bladeColors[i]
                layer.opacity = 1
                layer.path = blade
            }
            bell.fillColor = outfitColor(1, 1, 1)
            bell.strokeColor = outfitColor(0.85, 0.12, 0.30)
            bell.lineWidth = 1.4
            bell.path = ellipse(hub, r * 0.10, r * 0.10)
            // Star confetti (entrance only; pinwheel owns the
            // light layers afterwards).
            if elapsed < 1.2 {
                let stars = CGMutablePath()
                for i in 0..<10 {
                    let seed = Double(i) * 39.1
                    let u = petClamp(elapsed / 1.1, 0, 1)
                    stars.addPath(starPath(
                        PetPoint(x: c.x + sin(seed) * r * 1.4,
                                 y: domeY + r * 1.3
                                     - u * r * 2.4),
                        r * 0.11, clock * 3 + seed))
                }
                particleLayer.fillColor = outfitColor(
                    1, 0.80, 0.25, 0.95)
                particleLayer.path = stars
            }
        case .dragonBoat:
            // Zongzi hat: leaf-green pyramid with veins, rice
            // peeking at the base, red string wrap and knot,
            // blue wave scallops at the neck.
            let leaf = outfitColor(0.20, 0.62, 0.32)
            let leafDark = outfitColor(0.12, 0.42, 0.20)
            let apex = PetPoint(
                x: baseX + sin(tilt) * r * 0.35,
                y: domeY + r * 1.05 * squashY * pop)
            let baseL = PetPoint(x: baseX - r * 0.88 * squeeze,
                                 y: domeY - r * 0.08)
            let baseR = PetPoint(x: baseX + r * 0.88 * squeeze,
                                 y: domeY - r * 0.08)
            let tri = CGMutablePath()
            tri.move(to: pt(baseL))
            tri.addQuadCurve(to: pt(apex),
                             control: pt(PetPoint(
                                 x: baseX - r * 0.55 * squeeze,
                                 y: domeY + r * 0.55 * squashY)))
            tri.addQuadCurve(to: pt(baseR),
                             control: pt(PetPoint(
                                 x: baseX + r * 0.55 * squeeze,
                                 y: domeY + r * 0.55 * squashY)))
            tri.addQuadCurve(to: pt(baseL),
                             control: pt(PetPoint(
                                 x: baseX, y: domeY + r * 0.14)))
            tri.closeSubpath()
            hood.fillColor = leaf
            hood.strokeColor = leafDark
            hood.lineWidth = 1.2
            hood.path = tri
            // Leaf veins from apex to base + centre fold shade.
            let veins = CGMutablePath()
            for f in [-0.7, -0.35, 0.0, 0.35, 0.7] {
                veins.move(to: pt(apex))
                veins.addQuadCurve(
                    to: pt(PetPoint(
                        x: baseX + f * r * 1.15 * squeeze,
                        y: domeY - r * 0.02)),
                    control: pt(PetPoint(
                        x: baseX + f * r * 0.75 * squeeze,
                        y: domeY + r * 0.50 * squashY)))
            }
            detailA.strokeColor = leafDark.copy(alpha: 0.65)
            detailA.lineWidth = 1.3
            detailA.path = veins
            let fold = CGMutablePath()
            fold.move(to: pt(apex))
            fold.addLine(to: pt(PetPoint(
                x: baseX + r * 0.88 * squeeze, y: domeY - r * 0.08)))
            fold.addLine(to: pt(PetPoint(x: baseX,
                                         y: domeY - r * 0.08)))
            fold.closeSubpath()
            detailB.fillColor = leafDark.copy(alpha: 0.30)
            detailB.path = fold
            // Rice peeking under the leaf + red string.
            hatBrim.fillColor = outfitColor(1, 0.98, 0.92)
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.06),
                r * 0.90 * squeeze, r * 0.17)
            let string = CGMutablePath()
            for at in [0.30, 0.52] {
                let y = domeY + r * at * squashY
                let half = r * (0.88 - at * 0.75) * squeeze
                string.move(to: pt(PetPoint(x: baseX - half, y: y)))
                string.addQuadCurve(
                    to: pt(PetPoint(x: baseX + half, y: y)),
                    control: pt(PetPoint(x: baseX,
                                         y: y - r * 0.10)))
            }
            detailC.strokeColor = outfitColor(0.88, 0.14, 0.12)
            detailC.lineWidth = 2.2
            detailC.lineCap = .round
            detailC.path = string
            bell.fillColor = outfitColor(0.88, 0.14, 0.12)
            bell.path = ellipse(
                PetPoint(x: baseX, y: domeY + r * 0.40 * squashY),
                r * 0.11, r * 0.11)
            // Wave scallops at the neck.
            let waves = CGMutablePath()
            for i in 0..<7 {
                let f = Double(i) / 6 - 0.5
                waves.addPath(ellipse(
                    PetPoint(x: baseX + f * r * 1.55 * squeeze,
                             y: c.y - r * 0.76 * squashY
                                 + sin(clock * 3 + Double(i)) * 1.2),
                    r * 0.17, r * 0.11))
            }
            scarf.fillColor = outfitColor(0.25, 0.60, 0.92, 0.92)
            scarf.path = waves
        case .midAutumn:
            // Jade-rabbit ears (long, pink inner, gentle flop),
            // glowing moon with craters, osmanthus clusters,
            // twinkling stars, navy cap.
            capDome(outfitColor(0.25, 0.32, 0.72),
                    r * 0.84 * squeeze, r * 0.78 * squashY)
            hatBrim.fillColor = outfitColor(0.55, 0.65, 0.98)
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.02),
                r * 0.86 * squeeze, r * 0.15)
            for (side, ear, inner) in
                [(-1.0, earL, earInnerL), (1.0, earR, earInnerR)] {
                let flop = sin(clock * 1.8
                               + (side > 0 ? 0.9 : 0))
                    * (isSleeping ? 0.10 : 0.05)
                    + (isSleeping ? 0.35 : 0)
                let root = PetPoint(
                    x: baseX + side * r * 0.40 * squeeze,
                    y: domeY + r * 0.42 * squashY)
                let tipE = root + PetPoint(
                    x: side * r * (0.22 + flop) * squeeze,
                    y: r * 0.95 * pop)
                let earPath = CGMutablePath()
                earPath.move(to: pt(root + PetPoint(
                    x: -side * r * 0.16, y: 0)))
                earPath.addQuadCurve(
                    to: pt(tipE),
                    control: pt(root + PetPoint(
                        x: -side * r * 0.22, y: r * 0.55 * pop)))
                earPath.addQuadCurve(
                    to: pt(root + PetPoint(x: side * r * 0.16, y: 0)),
                    control: pt(root + PetPoint(
                        x: side * r * 0.30, y: r * 0.55 * pop)))
                earPath.closeSubpath()
                ear.fillColor = outfitColor(1, 0.98, 0.96)
                ear.strokeColor = outfitColor(0.80, 0.78, 0.88)
                ear.lineWidth = 1
                ear.path = earPath
                let innerPath = CGMutablePath()
                let iRoot = root + PetPoint(x: 0, y: r * 0.10)
                let iTip = tipE + PetPoint(x: 0, y: -r * 0.16)
                innerPath.move(to: pt(iRoot + PetPoint(
                    x: -side * r * 0.08, y: 0)))
                innerPath.addQuadCurve(
                    to: pt(iTip),
                    control: pt(iRoot + PetPoint(
                        x: -side * r * 0.11, y: r * 0.42 * pop)))
                innerPath.addQuadCurve(
                    to: pt(iRoot + PetPoint(x: side * r * 0.08, y: 0)),
                    control: pt(iRoot + PetPoint(
                        x: side * r * 0.15, y: r * 0.42 * pop)))
                innerPath.closeSubpath()
                inner.fillColor = outfitColor(0.99, 0.76, 0.82)
                inner.path = innerPath
            }
            // Moon at the side, glowing, craters.
            let moon = PetPoint(
                x: baseX + r * 1.02 * squeeze,
                y: domeY + r * 0.78 * squashY)
            bell.fillColor = outfitColor(1, 0.88, 0.55)
            bell.shadowColor = outfitColor(1, 0.85, 0.45)
            bell.shadowRadius = 4
            bell.shadowOpacity = isSleeping ? 0.35 : 0.55
            bell.path = ellipse(moon, r * 0.34 * pop, r * 0.34 * pop)
            let craters = CGMutablePath()
            for (dx, dy, cr) in [(-0.12, 0.10, 0.09),
                                 (0.14, -0.06, 0.07),
                                 (0.02, 0.20, 0.05)]
                as [(Double, Double, Double)] {
                craters.addPath(ellipse(
                    moon + PetPoint(x: dx * r, y: dy * r),
                    cr * r, cr * r))
            }
            detailA.fillColor = outfitColor(0.92, 0.74, 0.38, 0.8)
            detailA.path = craters
            // Osmanthus clusters on the cap.
            let flowers = CGMutablePath()
            for (dx, dy) in [(-0.58, 0.34), (0.52, 0.46),
                             (-0.18, 0.60)] as [(Double, Double)] {
                let p = PetPoint(x: baseX + dx * r * squeeze,
                                 y: domeY + dy * r * squashY)
                for k in 0..<6 {
                    let a = Double(k) / 6 * 2 * .pi
                    flowers.addPath(ellipse(
                        p + PetPoint(x: cos(a) * 3.2,
                                     y: sin(a) * 3.2), 2.4, 2.4))
                }
            }
            detailB.fillColor = outfitColor(1, 0.78, 0.30)
            detailB.path = flowers
            // Twinkling stars.
            let stars = CGMutablePath()
            for i in 0..<8 {
                let seed = Double(i) * 51.7
                let twinkle = 0.6 + 0.4 * sin(clock * 3 + seed)
                stars.addPath(starPath(
                    PetPoint(x: c.x + sin(seed) * r * 1.45,
                             y: domeY + r * (0.5
                                 + abs(cos(seed)) * 0.9)),
                    r * 0.09 * twinkle, seed))
            }
            particleLayer.fillColor = outfitColor(1, 0.92, 0.65, 0.9)
            particleLayer.path = stars
        case .halloween:
            // Pumpkin cap: ribbed orange dome, curled stem,
            // carved glowing face, bats fluttering round.
            let orange = outfitColor(0.95, 0.52, 0.12)
            capDome(orange, r * 0.92 * squeeze, r * 0.92 * squashY)
            let ribs = CGMutablePath()
            for k in -3...3 {
                let f = Double(k) / 3
                ribs.move(to: pt(PetPoint(
                    x: baseX + f * r * 0.30 * squeeze,
                    y: domeY + r * 0.78 * squashY)))
                ribs.addQuadCurve(
                    to: pt(PetPoint(
                        x: baseX + f * r * 0.88 * squeeze,
                        y: domeY - r * 0.06)),
                    control: pt(PetPoint(
                        x: baseX + f * r * 1.02 * squeeze,
                        y: domeY + r * 0.38 * squashY)))
            }
            detailA.strokeColor = outfitColor(0.72, 0.34, 0.05, 0.65)
            detailA.lineWidth = 1.6
            detailA.path = ribs
            // Curled stem.
            let stem = CGMutablePath()
            let stemBase = PetPoint(
                x: baseX + sin(tilt) * r * 0.3,
                y: domeY + r * 0.80 * squashY)
            stem.move(to: pt(stemBase + PetPoint(x: -r * 0.09, y: 0)))
            stem.addQuadCurve(
                to: pt(stemBase + PetPoint(x: r * 0.16,
                                           y: r * 0.34 * pop)),
                control: pt(stemBase + PetPoint(x: -r * 0.04,
                                                y: r * 0.26)))
            stem.addQuadCurve(
                to: pt(stemBase + PetPoint(x: r * 0.30,
                                           y: r * 0.22 * pop)),
                control: pt(stemBase + PetPoint(x: r * 0.34,
                                                y: r * 0.42)))
            stem.addQuadCurve(
                to: pt(stemBase + PetPoint(x: r * 0.10, y: 0)),
                control: pt(stemBase + PetPoint(x: r * 0.16,
                                                y: r * 0.12)))
            stem.closeSubpath()
            bell.fillColor = outfitColor(0.30, 0.55, 0.25)
            bell.path = stem
            // Carved face, glowing from inside.
            let glow = CGMutablePath()
            for side in [-1.0, 1.0] {
                let eye = PetPoint(
                    x: baseX + side * r * 0.34 * squeeze,
                    y: domeY + r * 0.42 * squashY)
                glow.move(to: pt(eye + PetPoint(x: 0, y: r * 0.14)))
                glow.addLine(to: pt(eye + PetPoint(
                    x: -side * r * 0.15, y: -r * 0.10)))
                glow.addLine(to: pt(eye + PetPoint(
                    x: side * r * 0.15, y: -r * 0.10)))
                glow.closeSubpath()
            }
            let grinY = domeY + r * 0.10 * squashY
            glow.move(to: pt(PetPoint(
                x: baseX - r * 0.52 * squeeze, y: grinY)))
            for i in 0...6 {
                let f = Double(i) / 6
                let x = baseX + (f - 0.5) * r * 1.04 * squeeze
                let y = grinY - sin(f * .pi) * r * 0.16
                    + (i % 2 == 0 ? 0 : r * 0.09)
                glow.addLine(to: pt(PetPoint(x: x, y: y)))
            }
            for i in stride(from: 6, through: 0, by: -1) {
                let f = Double(i) / 6
                let x = baseX + (f - 0.5) * r * 1.04 * squeeze
                let y = grinY - sin(f * .pi) * r * 0.16
                    - r * 0.10 + (i % 2 == 0 ? r * 0.05 : 0)
                glow.addLine(to: pt(PetPoint(x: x, y: y)))
            }
            glow.closeSubpath()
            detailB.fillColor = outfitColor(1, 0.82, 0.30)
            detailB.shadowColor = outfitColor(1, 0.70, 0.20)
            detailB.shadowRadius = 6
            detailB.shadowOpacity = isSleeping ? 0.35
                : Float(0.75 + 0.25 * sin(clock * 6))
            detailB.path = glow
            hatBrim.fillColor = outfitColor(0.72, 0.34, 0.05)
            hatBrim.path = ellipse(
                PetPoint(x: baseX, y: domeY - r * 0.06),
                r * 0.94 * squeeze, r * 0.14)
            // Bats fluttering round the dome.
            if !isSleeping {
                let bats = CGMutablePath()
                for i in 0..<3 {
                    let a = clock * (0.9 + Double(i) * 0.23)
                        + Double(i) * 2.2
                    let p = PetPoint(
                        x: c.x + cos(a) * r * 1.45,
                        y: domeY + r * 0.75 + sin(a * 2.3) * r * 0.28)
                    let flap = sin(clock * 14 + Double(i) * 2)
                        * r * 0.10
                    let s = r * 0.20
                    bats.move(to: pt(p))
                    bats.addQuadCurve(
                        to: pt(p + PetPoint(x: -s, y: flap)),
                        control: pt(p + PetPoint(
                            x: -s * 0.5, y: s * 0.55 + flap)))
                    bats.addQuadCurve(
                        to: pt(p + PetPoint(x: -s * 0.35, y: -s * 0.3)),
                        control: pt(p + PetPoint(
                            x: -s * 0.7, y: -s * 0.1)))
                    bats.addLine(to: pt(p + PetPoint(
                        x: 0, y: -s * 0.45)))
                    bats.addLine(to: pt(p + PetPoint(
                        x: s * 0.35, y: -s * 0.3)))
                    bats.addQuadCurve(
                        to: pt(p + PetPoint(x: s, y: flap)),
                        control: pt(p + PetPoint(
                            x: s * 0.7, y: -s * 0.1)))
                    bats.addQuadCurve(
                        to: pt(p),
                        control: pt(p + PetPoint(
                            x: s * 0.5, y: s * 0.55 + flap)))
                    bats.closeSubpath()
                }
                particleLayer.fillColor = outfitColor(
                    0.16, 0.12, 0.28, 0.92)
                particleLayer.path = bats
            }
        case .birthday:
            // Cake hat: two tiers with icing drips and
            // sprinkles, three striped candles with flickering
            // flames, confetti on entrance.
            let cakeBase = PetPoint(x: baseX, y: domeY - r * 0.02)
            let tier1 = CGMutablePath()
            tier1.addRect(CGRect(
                x: cakeBase.x - r * 0.78 * squeeze,
                y: cakeBase.y,
                width: r * 1.56 * squeeze,
                height: r * 0.42 * pop))
            hood.fillColor = outfitColor(0.98, 0.72, 0.82)
            hood.path = tier1
            let icing = CGMutablePath()
            icing.addRect(CGRect(
                x: cakeBase.x - r * 0.80 * squeeze,
                y: cakeBase.y + r * 0.34 * pop,
                width: r * 1.60 * squeeze,
                height: r * 0.12 * pop))
            for i in 0..<8 {
                let f = Double(i) / 7 - 0.5
                icing.addPath(ellipse(
                    PetPoint(x: cakeBase.x
                                 + f * r * 1.5 * squeeze,
                             y: cakeBase.y + r * 0.34 * pop),
                    r * 0.09, r * (0.10 + Double(i % 3) * 0.035)))
            }
            hatBrim.fillColor = outfitColor(1, 0.96, 0.90)
            hatBrim.path = icing
            let tier2 = CGMutablePath()
            tier2.addRect(CGRect(
                x: cakeBase.x - r * 0.54 * squeeze,
                y: cakeBase.y + r * 0.46 * pop,
                width: r * 1.08 * squeeze,
                height: r * 0.36 * pop))
            detailA.fillColor = outfitColor(0.72, 0.85, 0.98)
            detailA.path = tier2
            let icing2 = CGMutablePath()
            icing2.addRect(CGRect(
                x: cakeBase.x - r * 0.56 * squeeze,
                y: cakeBase.y + r * 0.74 * pop,
                width: r * 1.12 * squeeze,
                height: r * 0.11 * pop))
            for i in 0..<6 {
                let f = Double(i) / 5 - 0.5
                icing2.addPath(ellipse(
                    PetPoint(x: cakeBase.x
                                 + f * r * 1.02 * squeeze,
                             y: cakeBase.y + r * 0.74 * pop),
                    r * 0.08, r * 0.10))
            }
            detailB.fillColor = outfitColor(1, 0.96, 0.90)
            detailB.path = icing2
            // Sprinkles.
            let sprinkles = CGMutablePath()
            for i in 0..<18 {
                let seed = Double(i) * 29.7
                let x = cakeBase.x + sin(seed) * r * 0.68 * squeeze
                let y = cakeBase.y + r * (0.10
                    + abs(cos(seed * 1.7)) * 0.24) * pop
                sprinkles.move(to: pt(PetPoint(x: x, y: y)))
                sprinkles.addLine(to: pt(PetPoint(
                    x: x + cos(seed) * 3.4, y: y + sin(seed) * 3.4)))
            }
            detailC.strokeColor = outfitColor(0.85, 0.12, 0.30)
            detailC.lineWidth = 2
            detailC.lineCap = .round
            detailC.path = sprinkles
            // Candles + flames.
            let candleColors = [outfitColor(0.95, 0.35, 0.45),
                                outfitColor(0.40, 0.80, 1),
                                outfitColor(0.45, 0.90, 0.55)]
            for i in 0..<3 {
                let x = cakeBase.x + Double(i - 1) * r * 0.34
                    * squeeze
                let topY = cakeBase.y + r * (0.85 + 0.34) * pop
                let candle = CGMutablePath()
                candle.addRect(CGRect(
                    x: x - r * 0.055, y: cakeBase.y + r * 0.85 * pop,
                    width: r * 0.11, height: r * 0.34 * pop))
                let layer = [earL, earR, bell][i]
                layer.fillColor = candleColors[i]
                layer.path = candle
                let flicker = isSleeping ? 0.55
                    : 1 + sin(clock * 11 + Double(i) * 2.3) * 0.16
                let flame = CGMutablePath()
                flame.move(to: pt(PetPoint(x: x,
                                           y: topY + r * 0.30
                                               * flicker)))
                flame.addQuadCurve(
                    to: pt(PetPoint(x: x - r * 0.085,
                                    y: topY + r * 0.05)),
                    control: pt(PetPoint(x: x - r * 0.10,
                                         y: topY + r * 0.20)))
                flame.addQuadCurve(
                    to: pt(PetPoint(x: x + r * 0.085,
                                    y: topY + r * 0.05)),
                    control: pt(PetPoint(x: x,
                                         y: topY - r * 0.03)))
                flame.addQuadCurve(
                    to: pt(PetPoint(x: x,
                                    y: topY + r * 0.30 * flicker)),
                    control: pt(PetPoint(x: x + r * 0.10,
                                         y: topY + r * 0.20)))
                flame.closeSubpath()
                let flameLayer = lightLayers[i]
                flameLayer.fillColor = outfitColor(1, 0.72, 0.22)
                flameLayer.shadowColor = outfitColor(1, 0.62, 0.15)
                flameLayer.shadowRadius = 6
                flameLayer.shadowOpacity = isSleeping ? 0.4 : 0.9
                flameLayer.opacity = 1
                flameLayer.path = flame
            }
            confetti(colors: [outfitColor(0.95, 0.35, 0.45),
                              outfitColor(1, 0.80, 0.25),
                              outfitColor(0.40, 0.80, 1),
                              outfitColor(0.45, 0.90, 0.55)],
                     count: 18)
        default:
            break
        }
    }


    /// Silhouette-changing festival props (2026-12-24 deep
    /// redesign, Carlton: "not all hats"). Back layer:
    /// lion mane, cupid/bat wings, cape, cloud, balloons,
    /// fireworks, magpie bridge. Front layer: held lantern,
    /// hugged heart/moon, bouquet, wrench, paddle+boat,
    /// flag, cornucopia, cake. Each has idle motion and an
    /// entrance beat; particles ride particleLayer only
    /// when the base outfit is not already using it.
    private func drawFestivalProps(
        _ outfit: PetOutfit, baseX: Double, domeY: Double,
        squeeze: Double, squashY: Double, elapsed: Double) {
        let c = center, r = radius
        let pop = PetOutfitEntrance.popIn(elapsed: elapsed, at: 0.05)
        guard pop > 0.02, !mood.isPuddle else { return }
        let sway = isSleeping ? 0.15 : 1.0
        func heart(_ p: PetPoint, _ s: Double) -> CGPath {
            let path = CGMutablePath()
            path.move(to: pt(p + PetPoint(x: 0, y: -s)))
            path.addCurve(to: pt(p + PetPoint(x: -s, y: s * 0.35)),
                control1: pt(p + PetPoint(x: -s * 0.4, y: -s * 0.2)),
                control2: pt(p + PetPoint(x: -s * 1.1, y: s * 0.7)))
            path.addCurve(to: pt(p + PetPoint(x: 0, y: s * 0.55)),
                control1: pt(p + PetPoint(x: -s * 0.55, y: s * 1.05)),
                control2: pt(p + PetPoint(x: -s * 0.2, y: s * 0.75)))
            path.addCurve(to: pt(p + PetPoint(x: s, y: s * 0.35)),
                control1: pt(p + PetPoint(x: s * 0.2, y: s * 0.75)),
                control2: pt(p + PetPoint(x: s * 0.55, y: s * 1.05)))
            path.addCurve(to: pt(p + PetPoint(x: 0, y: -s)),
                control1: pt(p + PetPoint(x: s * 1.1, y: s * 0.7)),
                control2: pt(p + PetPoint(x: s * 0.4, y: -s * 0.2)))
            path.closeSubpath(); return path
        }
        func star(_ p: PetPoint, _ rad: Double) -> CGPath {
            let path = CGMutablePath()
            for i in 0..<10 {
                let a = Double.pi / 2 + Double(i) * Double.pi / 5
                let rr = i % 2 == 0 ? rad : rad * 0.45
                let q = PetPoint(x: p.x + cos(a) * rr,
                                 y: p.y + sin(a) * rr)
                if i == 0 { path.move(to: pt(q)) }
                else { path.addLine(to: pt(q)) }
            }
            path.closeSubpath(); return path
        }
        switch outfit {
        case .springFestival:
            // Lion-dance mane: scalloped red/gold ring round
            // the face, beard tassels, red packets raining.
            let mane = CGMutablePath(), trim = CGMutablePath()
            for i in 0..<14 {
                let a = Double(i) / 14 * 2 * .pi
                    + sin(clock * 2.4) * 0.03 * sway
                let rr = r * (1.08 + 0.06 * sin(clock * 3 + Double(i))) * pop
                let p = PetPoint(x: c.x + cos(a) * rr * squeeze,
                                 y: c.y + r * 0.12 + sin(a) * rr * squashY)
                mane.addPath(ellipse(p, r * 0.30, r * 0.30))
                trim.addPath(ellipse(p, r * 0.13, r * 0.13))
            }
            propBack.fillColor = outfitColor(0.85, 0.10, 0.12)
            propBack.strokeColor = outfitColor(0.98, 0.78, 0.25)
            propBack.lineWidth = 2; propBack.path = mane
            propBackDetail.fillColor = outfitColor(1, 0.85, 0.35)
            propBackDetail.path = trim
            let packets = CGMutablePath(), dots = CGMutablePath()
            for i in 0..<9 {
                let seed = Double(i) * 39.7
                let u = (clock * 0.22 + Double(i) / 9)
                    .truncatingRemainder(dividingBy: 1)
                let x = c.x + sin(seed) * r * 1.45
                    + sin(clock * 3 + seed) * 3
                let y = domeY + r * 1.5 - u * r * 3.1
                packets.addRect(CGRect(x: x - 4, y: y - 6,
                                       width: 8, height: 12))
                dots.addPath(ellipse(PetPoint(x: x, y: y), 2, 2))
            }
            propFront.fillColor = outfitColor(0.88, 0.12, 0.14, 0.95)
            propFront.path = packets
            propFrontDetail.fillColor = outfitColor(1, 0.82, 0.30)
            propFrontDetail.path = dots
        case .lantern:
            // Held lantern on a stick, pendulum sway, warm
            // glow; tangyuan bowl low in front.
            let grip = PetPoint(x: c.x + r * 0.82 * squeeze,
                                y: c.y - r * 0.25)
            let ang = sin(clock * 1.9) * 0.22 * sway
            let lamp = grip + PetPoint(x: sin(ang) * r * 1.15 + r * 0.35,
                                       y: r * 0.95 * pop)
            let stick = CGMutablePath()
            stick.move(to: pt(grip)); stick.addLine(to: pt(lamp))
            stick.move(to: pt(lamp + PetPoint(x: 0, y: -r * 0.42)))
            stick.addLine(to: pt(lamp + PetPoint(
                x: sin(clock * 2.6) * 3, y: -r * 0.78)))
            propFront.strokeColor = outfitColor(0.45, 0.28, 0.12)
            propFront.lineWidth = 2.4; propFront.lineCap = .round
            propFront.path = stick
            let body = CGMutablePath()
            body.addPath(ellipse(lamp, r * 0.46, r * 0.40))
            propFrontDetail.fillColor = outfitColor(0.92, 0.22, 0.16)
            propFrontDetail.strokeColor = outfitColor(1, 0.80, 0.35)
            propFrontDetail.lineWidth = 1.6
            propFrontDetail.shadowColor = outfitColor(1, 0.65, 0.25)
            propFrontDetail.shadowRadius = 9
            propFrontDetail.shadowOpacity = Float(
                0.65 + 0.3 * sin(clock * 2.2))
            propFrontDetail.path = body
            let bowl = CGMutablePath()
            bowl.addPath(ellipse(PetPoint(x: baseX, y: c.y - r * 1.05),
                                 r * 0.52, r * 0.20))
            for dx in [-0.28, 0.0, 0.28] {
                bowl.addPath(ellipse(PetPoint(
                    x: baseX + dx * r,
                    y: c.y - r * 0.92 + abs(sin(clock * 3 + dx * 8)) * 2),
                    r * 0.15, r * 0.13))
            }
            propBack.fillColor = outfitColor(0.35, 0.55, 0.95)
            propBack.path = bowl
        case .valentine:
            // Cupid wings behind, big hugged heart beating.
            let wings = CGMutablePath()
            for side in [-1.0, 1.0] {
                let flap = sin(clock * 3.4) * 0.16 * sway
                for k in 0..<3 {
                    let root = PetPoint(x: c.x + side * r * 0.55,
                                        y: c.y + r * (0.45 - Double(k) * 0.28))
                    let tip = root + PetPoint(
                        x: side * r * (1.15 - Double(k) * 0.16) * pop,
                        y: r * (0.55 - Double(k) * 0.30 + flap))
                    wings.move(to: pt(root))
                    wings.addQuadCurve(to: pt(tip), control: pt(
                        root + PetPoint(x: side * r * 0.6, y: r * 0.42)))
                    wings.addQuadCurve(to: pt(root + PetPoint(
                        x: side * r * 0.18, y: -r * 0.24)),
                        control: pt(tip + PetPoint(
                            x: -side * r * 0.3, y: -r * 0.34)))
                    wings.closeSubpath()
                }
            }
            propBack.fillColor = outfitColor(1, 0.92, 0.96, 0.97)
            propBack.strokeColor = outfitColor(0.96, 0.65, 0.78)
            propBack.lineWidth = 1.4; propBack.path = wings
            let beat = 1 + 0.07 * pow(max(0, sin(clock * 5.2)), 3)
            propFront.fillColor = outfitColor(0.96, 0.28, 0.45)
            propFront.strokeColor = outfitColor(0.78, 0.10, 0.28)
            propFront.lineWidth = 1.6
            propFront.path = heart(PetPoint(
                x: baseX, y: c.y - r * 0.72), r * 0.52 * beat * pop)
            let shine = CGMutablePath()
            shine.addPath(ellipse(PetPoint(
                x: baseX - r * 0.20, y: c.y - r * 0.48),
                r * 0.10, r * 0.16))
            propFrontDetail.fillColor = outfitColor(1, 1, 1, 0.55)
            propFrontDetail.path = shine
        case .womensDay:
            // Bouquet of mimosa + tulips held in front,
            // petals drifting. No stereotypes.
            let stems = CGMutablePath(), blooms = CGMutablePath()
            let tulips = CGMutablePath()
            let hold = PetPoint(x: baseX, y: c.y - r * 1.02)
            for i in 0..<7 {
                let f = Double(i) / 6 - 0.5
                let top = PetPoint(
                    x: baseX + f * r * 1.25 * squeeze,
                    y: c.y - r * 0.18 + (0.5 - abs(f)) * r * 0.42)
                stems.move(to: pt(hold))
                stems.addQuadCurve(to: pt(top), control: pt(
                    PetPoint(x: (hold.x + top.x) / 2,
                             y: (hold.y + top.y) / 2)))
                if i % 2 == 0 {
                    for k in 0..<5 {
                        blooms.addPath(ellipse(top + PetPoint(
                            x: sin(Double(k) * 2.4) * 4,
                            y: cos(Double(k) * 2.4) * 4), 3.4, 3.4))
                    }
                } else {
                    tulips.addPath(ellipse(top, r * 0.13, r * 0.19))
                }
            }
            propFront.strokeColor = outfitColor(0.25, 0.62, 0.35)
            propFront.lineWidth = 2.2; propFront.lineCap = .round
            propFront.path = stems
            propFrontDetail.fillColor = outfitColor(1, 0.82, 0.25)
            propFrontDetail.path = blooms
            propBack.fillColor = outfitColor(0.92, 0.42, 0.62)
            propBack.path = tulips
        case .labour:
            // Reflective vest + big wrench + sweat drops.
            let vest = CGMutablePath()
            vest.addPath(ellipse(PetPoint(x: c.x, y: c.y - r * 0.78),
                                 r * 0.92 * squeeze, r * 0.52 * squashY))
            propBack.fillColor = outfitColor(0.98, 0.48, 0.10)
            propBack.path = vest
            let stripes = CGMutablePath()
            for dy in [-0.62, -0.92] {
                stripes.addRect(CGRect(
                    x: c.x - r * 0.82 * squeeze, y: c.y + dy * r,
                    width: r * 1.64 * squeeze, height: r * 0.11))
            }
            propBackDetail.fillColor = outfitColor(0.88, 0.92, 0.97)
            propBackDetail.path = stripes
            let grip = PetPoint(x: c.x + r * 0.95, y: c.y - r * 0.35)
            let ang = -0.7 + sin(clock * 2.8) * 0.18 * sway
            let head = grip + PetPoint(x: cos(ang) * r * 1.05,
                                       y: -sin(ang) * r * 1.05)
            let wrench = CGMutablePath()
            wrench.move(to: pt(grip)); wrench.addLine(to: pt(head))
            propFront.strokeColor = outfitColor(0.55, 0.60, 0.68)
            propFront.lineWidth = 5; propFront.lineCap = .round
            propFront.path = wrench
            let jaw = CGMutablePath()
            jaw.addPath(ellipse(head, r * 0.24, r * 0.24))
            jaw.addPath(ellipse(head + PetPoint(x: r * 0.13, y: r * 0.13),
                                r * 0.15, r * 0.15))
            propFrontDetail.fillColor = outfitColor(0.68, 0.73, 0.80)
            propFrontDetail.strokeColor = outfitColor(0.38, 0.42, 0.50)
            propFrontDetail.lineWidth = 1.4
            propFrontDetail.path = jaw
            let sweat = CGMutablePath()
            for i in 0..<3 {
                let u = (clock * 0.55 + Double(i) / 3)
                    .truncatingRemainder(dividingBy: 1)
                sweat.addPath(ellipse(PetPoint(
                    x: baseX + r * (0.72 + u * 0.35),
                    y: domeY + r * 0.28 - u * u * r * 0.8),
                    2.6, 3.8))
            }
            waterLayer.fillColor = outfitColor(0.45, 0.85, 1, 0.9)
            waterLayer.path = sweat
        case .children:
            // Three balloons lifting her, strings to one grip.
            let grip = PetPoint(x: c.x + r * 0.85, y: c.y - r * 0.3)
            let strings = CGMutablePath()
            let balloons: [(PetPoint, CGColor)] = [
                (PetPoint(x: c.x - r * 1.15, y: domeY + r * 0.95),
                 outfitColor(0.95, 0.35, 0.40)),
                (PetPoint(x: c.x + r * 0.15, y: domeY + r * 1.35),
                 outfitColor(1, 0.80, 0.25)),
                (PetPoint(x: c.x + r * 1.30, y: domeY + r * 0.90),
                 outfitColor(0.35, 0.75, 1)),
            ]
            for (i, (p, _)) in balloons.enumerated() {
                let bob = sin(clock * 1.8 + Double(i) * 2.1) * 3 * sway
                let q = p + PetPoint(x: bob, y: bob * 0.6)
                strings.move(to: pt(grip))
                strings.addQuadCurve(to: pt(q + PetPoint(x: 0, y: -r * 0.42)),
                    control: pt(PetPoint(x: (grip.x + q.x) / 2 + bob,
                                         y: (grip.y + q.y) / 2)))
                let layer = [propBack, propBackDetail, propFront][i]
                let body = CGMutablePath()
                body.addPath(ellipse(q, r * 0.42 * pop, r * 0.50 * pop))
                body.addPath(ellipse(q + PetPoint(x: -r * 0.14, y: r * 0.18),
                                     r * 0.10, r * 0.16))
                layer.fillColor = balloons[i].1
                layer.path = body
            }
            propFrontDetail.strokeColor = outfitColor(0.4, 0.4, 0.5, 0.8)
            propFrontDetail.lineWidth = 1.2
            propFrontDetail.path = strings
        case .dragonBoat:
            // Boat hull across the bottom, dragon head/tail,
            // paddle rowing, wave scallops.
            let rock = sin(clock * 2.2) * 0.05 * sway
            let hull = CGMutablePath()
            hull.move(to: pt(PetPoint(x: c.x - r * 1.55,
                                      y: c.y - r * 0.72 + rock * r)))
            hull.addQuadCurve(to: pt(PetPoint(
                x: c.x + r * 1.55, y: c.y - r * 0.72 - rock * r)),
                control: pt(PetPoint(x: c.x, y: c.y - r * 1.62)))
            hull.addQuadCurve(to: pt(PetPoint(
                x: c.x - r * 1.55, y: c.y - r * 0.72 + rock * r)),
                control: pt(PetPoint(x: c.x, y: c.y - r * 0.98)))
            hull.closeSubpath()
            propFront.fillColor = outfitColor(0.12, 0.62, 0.40)
            propFront.strokeColor = outfitColor(0.85, 0.18, 0.14)
            propFront.lineWidth = 2.6; propFront.path = hull
            let head = CGMutablePath()
            let hp = PetPoint(x: c.x + r * 1.55, y: c.y - r * 0.55)
            head.addPath(ellipse(hp, r * 0.30, r * 0.24))
            head.addPath(ellipse(hp + PetPoint(x: r * 0.22, y: -r * 0.05),
                                 r * 0.18, r * 0.13))
            head.move(to: pt(hp + PetPoint(x: -r * 0.1, y: r * 0.2)))
            head.addLine(to: pt(hp + PetPoint(x: -r * 0.28, y: r * 0.48)))
            head.addLine(to: pt(hp + PetPoint(x: r * 0.08, y: r * 0.24)))
            head.closeSubpath()
            propFrontDetail.fillColor = outfitColor(0.92, 0.55, 0.16)
            propFrontDetail.path = head
            let paddle = CGMutablePath()
            let grip = PetPoint(x: c.x + r * 0.85, y: c.y - r * 0.35)
            let stroke = sin(clock * 3.2) * 0.35 * sway
            let blade = grip + PetPoint(x: r * (0.55 + stroke),
                                        y: -r * 1.05)
            paddle.move(to: pt(grip)); paddle.addLine(to: pt(blade))
            paddle.addPath(ellipse(blade, r * 0.13, r * 0.26))
            propBack.strokeColor = outfitColor(0.55, 0.36, 0.18)
            propBack.fillColor = outfitColor(0.72, 0.50, 0.28)
            propBack.lineWidth = 3.4; propBack.lineCap = .round
            propBack.path = paddle
            let waves = CGMutablePath()
            for i in 0..<6 {
                let x = c.x - r * 1.5 + Double(i) * r * 0.6
                    + sin(clock * 3 + Double(i)) * 2
                waves.addPath(ellipse(PetPoint(x: x, y: groundY + 3),
                                      r * 0.30, r * 0.09))
            }
            waterLayer.fillColor = outfitColor(0.35, 0.75, 1, 0.75)
            waterLayer.path = waves
        case .qixi:
            // Magpie bridge arc behind, red thread, two stars.
            let bridge = CGMutablePath()
            for i in 0..<9 {
                let f = Double(i) / 8 - 0.5
                let p = PetPoint(x: c.x + f * r * 3.0,
                                 y: c.y - r * 0.95
                                     + (0.25 - f * f) * r * 1.5)
                bridge.addPath(ellipse(p, r * 0.24, r * 0.15))
            }
            propBack.fillColor = outfitColor(0.22, 0.28, 0.55)
            propBack.path = bridge
            let birds = CGMutablePath()
            for i in 0..<4 {
                let f = Double(i) / 3 - 0.5
                let p = PetPoint(x: c.x + f * r * 2.6,
                                 y: c.y - r * 0.62
                                     + (0.25 - f * f) * r * 1.5
                                     + sin(clock * 6 + Double(i) * 2) * 2)
                birds.addPath(ellipse(p, r * 0.17, r * 0.11))
                birds.move(to: pt(p))
                birds.addQuadCurve(to: pt(p + PetPoint(
                    x: -r * 0.34, y: r * 0.20)),
                    control: pt(p + PetPoint(x: -r * 0.18, y: r * 0.26)))
                birds.addQuadCurve(to: pt(p), control: pt(
                    p + PetPoint(x: -r * 0.10, y: r * 0.02)))
            }
            propBackDetail.fillColor = outfitColor(0.16, 0.18, 0.30)
            propBackDetail.path = birds
            let thread = CGMutablePath()
            thread.move(to: pt(PetPoint(x: c.x - r * 1.35,
                                        y: domeY + r * 0.75)))
            thread.addQuadCurve(to: pt(PetPoint(
                x: c.x + r * 1.35, y: domeY + r * 0.75)),
                control: pt(PetPoint(x: c.x, y: domeY + r * 0.15)))
            propFront.strokeColor = outfitColor(0.92, 0.20, 0.28)
            propFront.lineWidth = 2; propFront.path = thread
            let stars = CGMutablePath()
            stars.addPath(star(PetPoint(x: c.x - r * 1.35,
                                        y: domeY + r * 0.82), r * 0.20))
            stars.addPath(star(PetPoint(x: c.x + r * 1.35,
                                        y: domeY + r * 0.82), r * 0.20))
            propFrontDetail.fillColor = outfitColor(1, 0.88, 0.45)
            propFrontDetail.shadowColor = outfitColor(1, 0.82, 0.35)
            propFrontDetail.shadowRadius = 6
            propFrontDetail.shadowOpacity = 0.9
            propFrontDetail.path = stars
        case .midAutumn:
            // Sitting on a cloud, hugging a crescent moon,
            // full moon + rabbit ears behind.
            let moon = CGMutablePath()
            moon.addPath(ellipse(PetPoint(
                x: c.x + r * 1.05, y: domeY + r * 0.72),
                r * 0.58, r * 0.58))
            for side in [-1.0, 1.0] {
                moon.addPath(ellipse(PetPoint(
                    x: c.x + r * 1.05 + side * r * 0.20,
                    y: domeY + r * 1.38), r * 0.11, r * 0.30))
            }
            propBack.fillColor = outfitColor(1, 0.90, 0.62, 0.95)
            propBack.shadowColor = outfitColor(1, 0.85, 0.45)
            propBack.shadowRadius = 10; propBack.shadowOpacity = 0.8
            propBack.path = moon
            let cloud = CGMutablePath()
            let bob = sin(clock * 1.7) * 2.2 * sway
            for (dx, rr) in [(-0.95, 0.42), (-0.45, 0.55),
                             (0.05, 0.62), (0.55, 0.52),
                             (1.0, 0.40)] as [(Double, Double)] {
                cloud.addPath(ellipse(PetPoint(
                    x: c.x + dx * r, y: c.y - r * 1.18 + bob),
                    r * rr, r * rr * 0.62))
            }
            propBackDetail.fillColor = outfitColor(0.97, 0.98, 1, 0.97)
            propBackDetail.path = cloud
            let crescent = CGMutablePath()
            crescent.addPath(ellipse(PetPoint(
                x: baseX, y: c.y - r * 0.72), r * 0.42, r * 0.42))
            crescent.addPath(ellipse(PetPoint(
                x: baseX + r * 0.22, y: c.y - r * 0.62),
                r * 0.36, r * 0.36))
            propFront.fillColor = outfitColor(1, 0.84, 0.38)
            propFront.path = crescent
        case .nationalDay:
            // Waving flag held high + fireworks behind.
            let grip = PetPoint(x: c.x + r * 0.85, y: c.y - r * 0.35)
            let top = grip + PetPoint(x: r * 0.18, y: r * 1.85 * pop)
            let pole = CGMutablePath()
            pole.move(to: pt(grip)); pole.addLine(to: pt(top))
            propFront.strokeColor = outfitColor(0.72, 0.55, 0.30)
            propFront.lineWidth = 3; propFront.lineCap = .round
            propFront.path = pole
            let flag = CGMutablePath()
            let wave = sin(clock * 6) * r * 0.10 * sway
            flag.move(to: pt(top))
            flag.addQuadCurve(to: pt(top + PetPoint(
                x: r * 1.25, y: -r * 0.08 + wave)),
                control: pt(top + PetPoint(x: r * 0.62,
                                           y: r * 0.14 + wave)))
            flag.addLine(to: pt(top + PetPoint(
                x: r * 1.25, y: -r * 0.78 + wave * 0.6)))
            flag.addQuadCurve(to: pt(top + PetPoint(x: 0, y: -r * 0.72)),
                control: pt(top + PetPoint(x: r * 0.62,
                                           y: -r * 0.58 + wave)))
            flag.closeSubpath()
            propFrontDetail.fillColor = outfitColor(0.87, 0.12, 0.10)
            propFrontDetail.path = flag
            let stars = CGMutablePath()
            stars.addPath(star(top + PetPoint(x: r * 0.30,
                                              y: -r * 0.28), r * 0.17))
            for (dx, dy) in [(0.58, -0.14), (0.66, -0.34),
                             (0.66, -0.54), (0.58, -0.68)]
                as [(Double, Double)] {
                stars.addPath(ellipse(top + PetPoint(
                    x: dx * r, y: dy * r + wave * 0.5), 2.4, 2.4))
            }
            propBackDetail.fillColor = outfitColor(1, 0.87, 0.25)
            propBackDetail.path = stars
            let bursts = CGMutablePath()
            for (cx, cy, phase) in [(-1.35, 1.15, 0.0),
                                    (1.55, 1.55, 0.45)]
                as [(Double, Double, Double)] {
                let u = (clock * 0.45 + phase)
                    .truncatingRemainder(dividingBy: 1)
                let centre = PetPoint(x: c.x + cx * r,
                                      y: domeY + cy * r)
                for i in 0..<10 {
                    let a = Double(i) / 10 * 2 * .pi
                    let d = u * r * 0.62
                    bursts.move(to: pt(centre + PetPoint(
                        x: cos(a) * d * 0.72, y: sin(a) * d * 0.72)))
                    bursts.addLine(to: pt(centre + PetPoint(
                        x: cos(a) * d, y: sin(a) * d - u * u * 5)))
                }
            }
            propBack.strokeColor = outfitColor(1, 0.82, 0.35, 0.9)
            propBack.lineWidth = 2; propBack.lineCap = .round
            propBack.path = bursts
        case .halloween:
            // Cape + bat wings behind, pumpkin held in front.
            let cape = CGMutablePath()
            for side in [-1.0, 1.0] {
                let flap = sin(clock * 3.0) * 0.14 * sway
                cape.move(to: pt(PetPoint(x: c.x + side * r * 0.45,
                                          y: c.y + r * 0.55)))
                cape.addQuadCurve(to: pt(PetPoint(
                    x: c.x + side * r * 1.75 * pop,
                    y: c.y + r * (0.55 + flap))),
                    control: pt(PetPoint(x: c.x + side * r * 1.25,
                                         y: c.y + r * 0.95)))
                for k in 0..<3 {
                    let f = Double(k) / 3
                    cape.addQuadCurve(to: pt(PetPoint(
                        x: c.x + side * r * (1.75 - f * 1.25),
                        y: c.y - r * (0.55 + f * 0.55))),
                        control: pt(PetPoint(
                            x: c.x + side * r * (1.55 - f * 1.25),
                            y: c.y - r * (0.15 + f * 0.55))))
                }
                cape.closeSubpath()
            }
            propBack.fillColor = outfitColor(0.20, 0.12, 0.34, 0.97)
            propBack.strokeColor = outfitColor(0.42, 0.26, 0.62)
            propBack.lineWidth = 1.6; propBack.path = cape
            let pumpkin = CGMutablePath()
            let pc = PetPoint(x: baseX, y: c.y - r * 0.88)
            pumpkin.addPath(ellipse(pc, r * 0.52, r * 0.42))
            propFront.fillColor = outfitColor(0.96, 0.50, 0.12)
            propFront.strokeColor = outfitColor(0.72, 0.32, 0.05)
            propFront.lineWidth = 1.6; propFront.path = pumpkin
            let face = CGMutablePath()
            for side in [-1.0, 1.0] {
                face.move(to: pt(pc + PetPoint(x: side * r * 0.20,
                                               y: r * 0.16)))
                face.addLine(to: pt(pc + PetPoint(x: side * r * 0.34,
                                                  y: -r * 0.02)))
                face.addLine(to: pt(pc + PetPoint(x: side * r * 0.06,
                                                  y: -r * 0.02)))
                face.closeSubpath()
            }
            face.move(to: pt(pc + PetPoint(x: -r * 0.30, y: -r * 0.18)))
            for k in 0..<5 {
                face.addLine(to: pt(pc + PetPoint(
                    x: -r * 0.30 + Double(k) * r * 0.15,
                    y: -r * (k % 2 == 0 ? 0.18 : 0.30))))
            }
            face.closeSubpath()
            propFrontDetail.fillColor = outfitColor(1, 0.82, 0.30)
            propFrontDetail.shadowColor = outfitColor(1, 0.65, 0.15)
            propFrontDetail.shadowRadius = 7
            propFrontDetail.shadowOpacity = Float(
                0.7 + 0.3 * sin(clock * 7))
            propFrontDetail.path = face
        case .thanksgiving:
            // Harvest cornucopia spilling pumpkin/wheat/apples,
            // falling leaves. No turkey costume.
            let horn = CGMutablePath()
            horn.move(to: pt(PetPoint(x: c.x - r * 0.25,
                                      y: c.y - r * 0.55)))
            horn.addQuadCurve(to: pt(PetPoint(
                x: c.x + r * 1.25, y: c.y - r * 1.25)),
                control: pt(PetPoint(x: c.x + r * 0.75,
                                     y: c.y - r * 0.45)))
            horn.addQuadCurve(to: pt(PetPoint(
                x: c.x - r * 0.05, y: c.y - r * 1.05)),
                control: pt(PetPoint(x: c.x + r * 0.65,
                                     y: c.y - r * 1.05)))
            horn.closeSubpath()
            propFront.fillColor = outfitColor(0.78, 0.55, 0.28)
            propFront.strokeColor = outfitColor(0.55, 0.36, 0.15)
            propFront.lineWidth = 1.8; propFront.path = horn
            let produce = CGMutablePath()
            produce.addPath(ellipse(PetPoint(
                x: c.x - r * 0.35, y: c.y - r * 0.72),
                r * 0.34, r * 0.28))
            produce.addPath(ellipse(PetPoint(
                x: c.x - r * 0.78, y: c.y - r * 0.95),
                r * 0.20, r * 0.20))
            propFrontDetail.fillColor = outfitColor(0.94, 0.52, 0.14)
            propFrontDetail.path = produce
            let wheat = CGMutablePath()
            for i in 0..<5 {
                let f = Double(i) / 4 - 0.5
                let base = PetPoint(x: c.x - r * 0.25,
                                    y: c.y - r * 0.70)
                let tip = base + PetPoint(
                    x: f * r * 1.1 + sin(clock * 2 + Double(i)) * 2,
                    y: r * (0.85 - abs(f) * 0.35))
                wheat.move(to: pt(base)); wheat.addLine(to: pt(tip))
                wheat.addPath(ellipse(tip, r * 0.09, r * 0.16))
            }
            propBack.strokeColor = outfitColor(0.92, 0.72, 0.30)
            propBack.fillColor = outfitColor(0.96, 0.78, 0.38)
            propBack.lineWidth = 2; propBack.lineCap = .round
            propBack.path = wheat
            let leaves = CGMutablePath()
            for i in 0..<8 {
                let seed = Double(i) * 43.1
                let u = (clock * 0.18 + Double(i) / 8)
                    .truncatingRemainder(dividingBy: 1)
                leaves.addPath(ellipse(PetPoint(
                    x: c.x + sin(seed) * r * 1.4
                        + sin(clock * 2.5 + seed) * 4,
                    y: domeY + r * 1.4 - u * r * 2.9), 3.2, 2.0))
            }
            propBackDetail.fillColor = outfitColor(0.90, 0.48, 0.16, 0.9)
            propBackDetail.path = leaves
        case .birthday:
            // Streamer spirals behind the cake hat.
            let streamers = CGMutablePath()
            for side in [-1.0, 1.0] {
                var prev: PetPoint?
                for k in 0...16 {
                    let u = Double(k) / 16
                    let p = PetPoint(
                        x: c.x + side * r * (0.75 + u * 0.95)
                            + sin(u * 9 + clock * 3) * 3,
                        y: domeY + r * (0.85 - u * 1.15))
                    if let prev {
                        streamers.move(to: pt(prev))
                        streamers.addLine(to: pt(p))
                    }
                    prev = p
                }
            }
            propBack.strokeColor = outfitColor(0.95, 0.42, 0.62)
            propBack.lineWidth = 2.6; propBack.lineCap = .round
            propBack.path = streamers
        default:
            break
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
