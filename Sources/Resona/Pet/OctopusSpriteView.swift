import AppKit
import Combine
import QuartzCore
import SwiftUI

struct OctopusSpriteView: View {
    @ObservedObject var meter: LiveMeterState
    @ObservedObject var motion: PetMotionState
    let isRecording: Bool
    let isPaused: Bool
    let isThinking: Bool
    let isWhispering: Bool
    let hasSprout: Bool
    let isHovered: Bool
    let isDropTargeted: Bool
    let hasUpdate: Bool
    var isWatching: Bool = false
    var isChatSeated: Bool = false
    var attachedEdge: AttachEdge? = nil
    @ObservedObject var controller: OctopusPetController
    @ObservedObject var perception: PerceptionStore
    var outfit: PetOutfit? = nil
    var charGrabSeq: Int = 0
    var charGrabSample: String = ""
    let activityLively: Bool

    var body: some View {
        GooPetRepresentable(state: GooPetState(
            behaviour: motion.behaviour,
            isRecording: isRecording,
            isPaused: isPaused,
            isThinking: isThinking,
            isWhispering: isWhispering,
            hasSprout: hasSprout,
            isHovered: isHovered,
            isDropTargeted: isDropTargeted,
            isPatting: motion.isPatting,
            hasUpdate: hasUpdate,
            isWatching: isWatching,
            isChatSeated: isChatSeated,
            attachedEdge: attachedEdge,
            attachedSide: perception.attachedSide,
            previewEdge: perception.previewEdge,
            previewSide: perception.previewSide,
            previewStrength: AttachGeometry.magnetStrength(
                distance: perception.previewDistance),
            strandLengths: motion.strandLengths,
            strandDirection: motion.strandDirection,
            gazeOffset: motion.gazeOffset,
            squash: motion.squash,
            tentacleLagX: motion.tentacleLagX,
            faceSlosh: motion.faceSlosh,
            crawlPhase: motion.crawlPhase,
            level: isRecording ? max(meter.systemLevel, meter.micLevel) : 0,
            velocity: motion.petVelocity,
            cursorOffset: motion.cursorOffset,
            activityLively: activityLively,
            isMenuOpen: controller.isMenuOpen || controller.confirmStop,
            outfit: outfit,
            charGrabSeq: charGrabSeq,
            charGrabSample: charGrabSample,
            pokeCount: motion.pokeCount,
            patCount: motion.patCount,
            impactCount: motion.impactCount,
            impactNormal: motion.impactNormal,
            impactSpeed: motion.impactSpeed,
            impactIsFloor: motion.impactIsFloor,
            dropCount: motion.dropCount))
        .allowsHitTesting(false)
    }
}
