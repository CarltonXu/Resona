import Foundation

enum RecordingWorkflowPolicy {
    static func shouldSelectFinishedRecording(
        selectedRecordingIDAtStop: String?,
        finishedRecordingID: String,
        currentSelectedRecordingID: String?
    ) -> Bool {
        currentSelectedRecordingID == selectedRecordingIDAtStop
            || currentSelectedRecordingID == finishedRecordingID
    }
}

enum MaintenancePolicy {
    static func canMutateStorage(
        sessionIsActive: Bool,
        sessionIsFinalizing: Bool,
        isImportingMedia: Bool,
        isBusy: Bool
    ) -> Bool {
        !sessionIsActive && !sessionIsFinalizing && !isImportingMedia && !isBusy
    }
}
