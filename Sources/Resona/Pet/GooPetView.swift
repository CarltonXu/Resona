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
// Pet*Core; pure mood/strand/particle logic is there too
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
    var isChatSeated = false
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
    /// Visual CA canvas only — hit-testing stays exclusively in `PetMouseCatcher`.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // Palette: indigo goo, cyan resonance headphone.
    private static let goo = NSColor(srgbRed: 0.20, green: 0.17, blue: 0.72, alpha: 1).cgColor
    private static let gooDark = NSColor(srgbRed: 0.10, green: 0.08, blue: 0.42, alpha: 1).cgColor
    static let cyan = NSColor(srgbRed: 0.30, green: 0.92, blue: 1.0, alpha: 1).cgColor
    private static let ink = NSColor(srgbRed: 0.05, green: 0.04, blue: 0.22, alpha: 1).cgColor

    let ground = CAShapeLayer()
    let liquid = CALayer()          // indigo goo: body+legs+strands+arm
    let bodyLayer = CAShapeLayer()
    let legsLayer = CAShapeLayer()
    let armsLayer = CAShapeLayer()
    let strandLayers = (0..<3).map { _ in CAShapeLayer() }
    let cyanLiquid = CALayer()      // crisp over-ear headphone layer
    let bandLayer = CAShapeLayer()
    let bandHighlightLayer = CAShapeLayer()
    let cupCushionL = CAShapeLayer(), cupCushionR = CAShapeLayer()
    let cupL = CAShapeLayer(), cupR = CAShapeLayer()
    let cupHighlightL = CAShapeLayer(), cupHighlightR = CAShapeLayer()
    let cupCoreL = CAShapeLayer(), cupCoreR = CAShapeLayer()
    let ringPerspectiveL = CALayer(), ringPerspectiveR = CALayer()
    let ringGlowL = CAShapeLayer(), ringGlowR = CAShapeLayer()
    let ringGradientL = CAGradientLayer(), ringGradientR = CAGradientLayer()
    let ringMaskL = CAShapeLayer(), ringMaskR = CAShapeLayer()
    let shade = CAGradientLayer()
    let shadeMask = CALayer()
    let shadeBody = CAShapeLayer(), shadeLimbs = CAShapeLayer()
    let gloss = CAShapeLayer()
    let rim = CAShapeLayer()
    let eyeL = CAShapeLayer(), eyeR = CAShapeLayer()
    let eyeShadeL = CAShapeLayer(), eyeShadeR = CAShapeLayer()
    let pupilL = CAShapeLayer(), pupilR = CAShapeLayer()
    let sparkL = CAShapeLayer(), sparkR = CAShapeLayer()
    let lidL = CAShapeLayer(), lidR = CAShapeLayer()
    let swirl = CAShapeLayer()
    let blushL = CAShapeLayer(), blushR = CAShapeLayer()
    let mouth = CAShapeLayer()
    let sprout = CAShapeLayer()
    let hatCone = CAShapeLayer()
    let hatBrim = CAShapeLayer()
    let hatPom = CAShapeLayer()
    // Wardrobe pieces (drawOutfit): corgi ears/hood, Santa
    // bell/scarf/fairy lights, whale tail/apron/spout.
    let outfitBack = CAShapeLayer()   // whale tail, behind goo
    let earL = CAShapeLayer(), earR = CAShapeLayer()
    let earInnerL = CAShapeLayer(), earInnerR = CAShapeLayer()
    let hood = CAShapeLayer()
    let bell = CAShapeLayer()
    let scarf = CAShapeLayer(), scarfTail = CAShapeLayer()
    let scarfStripe = CAShapeLayer()
    let apron = CAShapeLayer(), apronMark = CAShapeLayer()
    let spout = CAShapeLayer()
    let lightLayers = (0..<4).map { _ in CAShapeLayer() }
    // Tako-grade Corgi hood (behind-goo ears, shaded fur
    // gradient + velvety texture + scalloped ruff + stitch).
    let corgiEarL = CAShapeLayer(), corgiEarR = CAShapeLayer()
    let corgiEarInnerL = CAShapeLayer(), corgiEarInnerR = CAShapeLayer()
    let corgiHood = CAGradientLayer(), corgiHoodMask = CAShapeLayer()
    let corgiFur = CALayer(), corgiFurMask = CAShapeLayer()
    let corgiFold = CAShapeLayer(), corgiStitch = CAShapeLayer()
    let corgiTrim = CAShapeLayer()
    // Tako-grade Whale Girl art layers & cat mouth.
    let whaleTailArt = CALayer(), whaleApronArt = CALayer()
    let whaleSpoutArt = CALayer(), whalePropLayer = CALayer()
    let whaleMouthIn = CAShapeLayer(), whaleMouthTongue = CAShapeLayer()
    let whaleLip = CAShapeLayer()
    let whaleSpritePool = (0..<18).map { _ in CALayer() }
    // Tako-style Santa snow cap, dual-sprite falling snow,
    // and pompom star/snow burst emitters.
    let santaSnowCap = CAShapeLayer()
    let santaSnow = CAEmitterLayer()
    let santaBurst = CAEmitterLayer()
    // Wardrobe detail/particle layers (2026-12-24 redo):
    // shading/trim/stitch bands, front details, splash crown,
    // tongue, airborne particles (snow/stars/hearts/bubbles/
    // confetti), and one text layer (the Spring Festival fu).
    let detailA = CAShapeLayer(), detailB = CAShapeLayer()
    let detailC = CAShapeLayer()
    let splashLayer = CAShapeLayer()
    let tongueLayer = CAShapeLayer()
    let particleLayer = CAShapeLayer()
    // Deep-redesign prop layers: silhouette changers behind
    // the goo (wings/cape/cloud/boat), held props in front,
    // and a dedicated water layer (ripples/drops/spout arcs).
    let propBack = CAShapeLayer()
    let propBackDetail = CAShapeLayer()
    let propFront = CAShapeLayer()
    let propFrontDetail = CAShapeLayer()
    let waterLayer = CAShapeLayer()
    let outfitText = CATextLayer()
    /// Character-grab tentacle (fused into the liquid) and the
    /// flying glyphs above everything.
    let grabLayer = CAShapeLayer()
    let glyphLayers = (0..<PetCharGrab.maxCharacters)
        .map { _ in CATextLayer() }
    let badge = CAShapeLayer()
    let bitsLayer = CAShapeLayer()
    let inkLayer = CAShapeLayer()
    let idleLines = CAShapeLayer()
    let idleInk = CAShapeLayer()
    let zLayer = CAShapeLayer()

    var state = GooPetState()
    var skin: GooSkin?
    var strands = GooStrands()
    var mood = PetMoodMachine()
    var particles = PetParticles()
    var clock: Double = 0
    private var lastTick: CFTimeInterval = 0
    private var displayLink: CADisplayLink?
    var blink: Double = 0
    var nextBlink: Double = 2.5
    var lid: Double = 1
    var heavy: Double = 0
    var sproutPop: Double = 0
    var sproutPopV: Double = 0
    var gaze = PetPoint.zero
    var turn: Double = 0
    var creep: Double = 0
    var hoverTime: Double = 0
    var leanCurrent = PetPoint.zero
    var cursorStillTime: Double = 0
    var lastCursorOffset = CGSize.zero
    var hopOffset: Double = 0
    var hopVelocity: Double = 0
    var peekOffset: Double = 0
    var peekSide: Double = 1
    var splatAmount: Double = 0
    var splatNormal = PetPoint(x: 0, y: 1)
    var splatUntil: Double = 0
    var localPop: Double = 0
    // Reaching arm (one leg, or the middle strand while attached).
    var armTip = PetPoint.zero
    var armTipV = PetPoint.zero
    var armOut: Double = 0
    var armArrived = false
    var armThick: Double = 1
    var armThickV: Double = 0
    var armLeg = 3
    var armPatUntil: Double = 0
    var armPatGoal: PetPoint?
    var doodleShape = 0
    var doodleDone = false
    var highFiveTouched = false
    // Event edge detection.
    private var wasWatching = false
    private var wasChatSeated = false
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
    var dressAt: Double = -10
    var entranceBeatsFired: Set<Int> = []
    var eyeCenter = PetPoint.zero
    var mouthCenter = PetPoint.zero
    var earSplay: [Double] = [0.1, 0.1]
    var earSplayV: [Double] = [0, 0]
    var corgiEarLen: [Double] = [1, 1]
    var corgiNextTwitch: Double = 3.0
    var corgiFurForRadius: Double = 0
    var hatSwing: Double = 0
    var hatSwingV: Double = 0
    var santaBend: Double = 0.86
    var santaBendV: Double = 0
    var bellSwing: Double = 0
    var bellSwingV: Double = 0
    var scarfSwing: Double = 0
    var scarfSwingV: Double = 0
    var santaAsleep = false
    var santaWasHappy = false
    var santaBurstAt: Double = -10
    var santaShakeAt: Double = -10
    var santaPomAt: PetPoint?
    var santaCellsForRadius: Double = 0
    var santaBurstToken = 0
    var lastVelocity = PetPoint.zero
    var tailLift: Double = 0
    var tailLiftV: Double = 0
    var wagPhase: Double = 0
    var spoutAt: Double = -10
    var spoutPower: Double = 1
    var splashEvents: [(start: Double, widthRadii: Double)] = []
    var waterDrops: [(p: PetPoint, v: PetPoint,
                              r: Double, life: Double)] = []
    var whaleSpriteUsed = 0
    var whaleBubbles: [(p: PetPoint, v: PetPoint, r: Double,
                        life: Double, full: Double)] = []
    var whaleNextBubble: Double = 0
    var whaleWasPetted = false
    var whaleWasHappy = false
    var whaleHearts: [(p: PetPoint, start: Double)] = []
    var whaleBusySince: Double? = nil
    var whaleBusyLength: Double = 0
    var whaleBusyEndedAt: Double = -100
    var whaleRainbowAt: Double = -100
    var whaleTailSide: Double = 0
    var whaleWagAmount: Double = 0.08
    var whaleWagSpeed: Double = 2.4
    private var wasSleepingForOutfit = false
    private var lastGrabSeq = 0
    var grabStart: Double? = nil
    var grabChars: [Character] = []
    var grabDirection = PetPoint(x: 1, y: 0)
    var grabScale: Double = 1

    let radius: Double = 30
    /// Body centre before hop/peek offsets. Stance is Tako's:
    /// feet 1.6 radii below the centre.
    private var baseCenter: PetPoint {
        PetPoint(x: Double(bounds.midX), y: Double(bounds.height) * 0.46)
    }
    var center: PetPoint {
        PetPoint(x: baseCenter.x + peekOffset,
                  y: baseCenter.y + hopOffset
                    - (mood.isPuddle ? radius * 0.30 : 0))
    }
    var groundY: Double { baseCenter.y - radius * 1.6 }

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

        cyanLiquid.shadowColor = Self.cyan
        cyanLiquid.shadowOffset = .zero
        root.addSublayer(cyanLiquid)

        bandLayer.fillColor = nil
        bandLayer.strokeColor = Self.cyan
        bandLayer.lineCap = .round
        cyanLiquid.addSublayer(bandLayer)

        bandHighlightLayer.fillColor = nil
        bandHighlightLayer.strokeColor = NSColor(srgbRed: 0.78, green: 0.99, blue: 1.0, alpha: 0.85).cgColor
        bandHighlightLayer.lineCap = .round
        cyanLiquid.addSublayer(bandHighlightLayer)

        // Signature bright cyan real-headphone materials (zero dark/black slabs):
        // soft ice-cyan plush cushion + classic bright cyan sculpted shell + crisp specular ridge.
        let cushionFill = NSColor(srgbRed: 0.68, green: 0.96, blue: 1.0, alpha: 1).cgColor
        let cushionStroke = NSColor(srgbRed: 0.16, green: 0.72, blue: 0.88, alpha: 0.95).cgColor
        let shellFill = Self.cyan
        let shellStroke = NSColor(srgbRed: 0.12, green: 0.64, blue: 0.84, alpha: 1).cgColor
        let shellGloss = NSColor(srgbRed: 0.82, green: 0.99, blue: 1.0, alpha: 0.80).cgColor
        let coreFill = NSColor(srgbRed: 0.56, green: 0.96, blue: 1.0, alpha: 1).cgColor
        let coreStroke = NSColor(srgbRed: 0.14, green: 0.70, blue: 0.88, alpha: 0.90).cgColor
        let ringSpectrum: [CGColor] = [
            NSColor(srgbRed: 0.25, green: 0.95, blue: 1.0, alpha: 1).cgColor,
            NSColor(srgbRed: 0.34, green: 0.56, blue: 1.0, alpha: 1).cgColor,
            NSColor(srgbRed: 0.68, green: 0.38, blue: 1.0, alpha: 1).cgColor,
            NSColor(srgbRed: 1.0, green: 0.42, blue: 0.72, alpha: 1).cgColor,
            NSColor(srgbRed: 0.28, green: 0.94, blue: 0.84, alpha: 1).cgColor,
            NSColor(srgbRed: 0.25, green: 0.95, blue: 1.0, alpha: 1).cgColor,
        ]

        for (cushion, cup, glossArc, core, persp, glow, grad, mask) in [
            (cupCushionL, cupL, cupHighlightL, cupCoreL, ringPerspectiveL, ringGlowL, ringGradientL, ringMaskL),
            (cupCushionR, cupR, cupHighlightR, cupCoreR, ringPerspectiveR, ringGlowR, ringGradientR, ringMaskR),
        ] {
            persp.opacity = 0
            glow.fillColor = nil
            glow.strokeColor = Self.cyan
            glow.shadowColor = Self.cyan
            glow.shadowOffset = .zero
            glow.shadowRadius = 4.5
            glow.shadowOpacity = 0.85
            persp.addSublayer(glow)

            grad.type = .conic
            grad.colors = ringSpectrum
            grad.startPoint = CGPoint(x: 0.5, y: 0.5)
            grad.endPoint = CGPoint(x: 0.5, y: 0.0)
            mask.fillColor = nil
            mask.strokeColor = NSColor.white.cgColor
            grad.mask = mask
            persp.addSublayer(grad)
            cyanLiquid.addSublayer(persp)

            cushion.fillColor = cushionFill
            cushion.strokeColor = cushionStroke
            cushion.lineWidth = 1.15
            cyanLiquid.addSublayer(cushion)

            cup.fillColor = shellFill
            cup.strokeColor = shellStroke
            cup.lineWidth = 1.35
            cyanLiquid.addSublayer(cup)

            glossArc.fillColor = nil
            glossArc.strokeColor = shellGloss
            glossArc.lineCap = .round
            cyanLiquid.addSublayer(glossArc)

            core.fillColor = coreFill
            core.strokeColor = coreStroke
            core.lineWidth = 1.0
            cyanLiquid.addSublayer(core)
        }

        // Wardrobe (Tako-style outfits, Resona's drawing):
        // pieces above the headphone band, below the face;
        // scarf/apron ride the body front, the whale tail
        // grows behind the goo. Colours set per outfit in
        // drawOutfit.
        root.insertSublayer(propBack, below: liquid)
        root.insertSublayer(propBackDetail, below: liquid)
        root.insertSublayer(outfitBack, below: liquid)
        for layer in [corgiEarL, corgiEarInnerL, corgiEarR, corgiEarInnerR,
                      whaleTailArt] {
            root.insertSublayer(layer, below: liquid)
        }
        corgiHood.mask = corgiHoodMask
        corgiFur.mask = corgiFurMask
        for layer in [earL, earR, earInnerL, earInnerR, hood,
                      corgiHood, corgiFur, corgiFold, corgiStitch,
                      corgiTrim, detailA, detailB, hatCone, hatBrim,
                      hatPom, bell, spout] {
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
                      whaleMouthIn, whaleMouthTongue, whaleLip,
                      sprout, badge, bitsLayer] {
            root.addSublayer(layer)
        }
        root.addSublayer(zLayer)
        // Body-front outfit pieces over the shade and face
        // layers, drawn low on the body, clear of eyes/mouth.
        for layer in [scarf, scarfTail, scarfStripe, apron,
                      apronMark, whaleApronArt, detailC, tongueLayer,
                      santaSnowCap,
                      propFront, propFrontDetail, whalePropLayer,
                      waterLayer, splashLayer, particleLayer,
                      whaleSpoutArt]
                      + whaleSpritePool + lightLayers {
            root.addSublayer(layer)
        }
        for layer in [whaleTailArt, whaleApronArt, whaleSpoutArt,
                      whalePropLayer] + whaleSpritePool {
            layer.contentsGravity = .resize
            layer.isHidden = true
        }
        setupCorgiStyleLayers()
        setupWhaleMouthLayers()
        root.addSublayer(santaSnow)
        root.addSublayer(santaBurst)
        setupSantaEffects()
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
        if newState.isChatSeated != wasChatSeated {
            wasChatSeated = newState.isChatSeated
            localPop = max(localPop, 0.55)
            skin?.kickAll(strength: 42, phase: Double.random(in: 0...6.28))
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
            // off (Tako Yule): hat/bell swing impulse + skin kick.
            hatSwingV += 7; bellSwingV += 14; scarfSwingV -= 4
            skin?.kickAll(strength: 70,
                          phase: Double.random(in: 0...6.28))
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

    func randoms(_ n: Int) -> [Double] {
        (0..<n).map { _ in Double.random(in: 0..<1) }
    }

    var isSleeping: Bool { state.behaviour == .sleeping }
    var isDragged: Bool { state.behaviour == .dragged }
    var isThrown: Bool { state.behaviour == .thrown }
    var isCrawling: Bool {
        if case .crawling = state.behaviour { return true }
        return false
    }
    var crawlDirection: Double {
        if case .crawling(let direction) = state.behaviour { return direction }
        return 0
    }
    var behaviourIsResting: Bool {
        state.behaviour == .idle || state.behaviour == .perched
    }

    /// Direction from the body toward the window it holds (or
    /// would hold): attached to the window's left edge, the pet
    /// sits left of it and reaches right, and so on.
    func edgeDirection(_ edge: AttachEdge?,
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
    func contentDirection(_ edge: AttachEdge?) -> PetPoint {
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

    func startHop(velocity: Double) {
        if hopOffset <= 0.5 { hopVelocity = velocity }
    }

    private func updatePace() {
        guard let link = displayLink else { return }
        let pace = PetFramePolicy.pace(
            behaviour: state.behaviour,
            isRecording: state.isRecording,
            isHovered: state.isHovered,
            isDropTargeted: state.isDropTargeted,
            isAttached: state.isWatching && !state.isChatSeated,
            strandsMoving: !strands.isSettled || !particles.isEmpty,
            moodActive: mood.isHappy || mood.isDizzy || mood.isGuilty
                || mood.isOops || mood.isPuddle || mood.isYawning
                || mood.isPeeking || mood.scene != nil
                || hopOffset > 0.5 || splatAmount > 0.01
                || grabStart != nil
                || clock - santaShakeAt < 0.8
                || (state.outfit.map {
                    clock - dressAt
                        < PetOutfitEntrance.duration(outfit: $0)
                } ?? false)
                || !splashEvents.isEmpty || !waterDrops.isEmpty
                || !whaleBubbles.isEmpty || !whaleHearts.isEmpty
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

}
