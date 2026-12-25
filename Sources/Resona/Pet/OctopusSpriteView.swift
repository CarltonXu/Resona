import AppKit
import Combine
import QuartzCore
import SwiftUI

struct OctopusSpriteView: View {
    @ObservedObject var meter: LiveMeterState
    let behaviour: PetBehaviour
    let isRecording: Bool
    let isPaused: Bool
    let isThinking: Bool
    let isWhispering: Bool
    let hasSprout: Bool
    let isHovered: Bool
    let isDropTargeted: Bool
    let isPatting: Bool
    let hasUpdate: Bool
    var isWatching: Bool = false
    var attachedEdge: AttachEdge? = nil
    let gazeOffset: CGSize
    let squash: Double
    let tentacleLagX: Double
    var faceSlosh: CGSize = .zero
    var tentacleOffsets: [Double] = []
    let crawlPhase: Double
    @ObservedObject var controller: OctopusPetController
    @ObservedObject var perception: PerceptionStore
    var outfit: PetOutfit? = nil
    var charGrabSeq: Int = 0
    var charGrabSample: String = ""
    let activityLively: Bool

    var body: some View {
        // Tako-style goo soft body (GooPetView.swift): liquid-fused
        // body/legs/strands/arm, spring skin, full expression and
        // idle-mischief set, cyan headphone as the state indicator.
        // Behaviour rules stay in the controller.
        GooPetRepresentable(state: GooPetState(
            behaviour: behaviour,
            isRecording: isRecording,
            isPaused: isPaused,
            isThinking: isThinking,
            isWhispering: isWhispering,
            hasSprout: hasSprout,
            isHovered: isHovered,
            isDropTargeted: isDropTargeted,
            isPatting: isPatting,
            hasUpdate: hasUpdate,
            isWatching: isWatching,
            attachedEdge: attachedEdge,
            attachedSide: perception.attachedSide,
            previewEdge: perception.previewEdge,
            previewSide: perception.previewSide,
            previewStrength: AttachGeometry.magnetStrength(
                distance: perception.previewDistance),
            strandLengths: controller.strandLengths,
            strandDirection: controller.strandDirection,
            gazeOffset: gazeOffset,
            squash: squash,
            tentacleLagX: tentacleLagX,
            faceSlosh: faceSlosh,
            crawlPhase: crawlPhase,
            level: isRecording ? max(meter.systemLevel, meter.micLevel) : 0,
            velocity: controller.petVelocity,
            cursorOffset: controller.cursorOffset,
            activityLively: activityLively,
            isMenuOpen: controller.isMenuOpen || controller.confirmStop,
            outfit: outfit,
            charGrabSeq: charGrabSeq,
            charGrabSample: charGrabSample,
            pokeCount: controller.pokeCount,
            patCount: controller.patCount,
            impactCount: controller.impactCount,
            impactNormal: controller.impactNormal,
            impactSpeed: controller.impactSpeed,
            impactIsFloor: controller.impactIsFloor,
            dropCount: controller.dropCount))
    }
}
