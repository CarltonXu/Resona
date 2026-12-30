import Foundation

@main
struct EnrollmentTests {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let truth = directory.appendingPathComponent("truth.rttm")
        let output = directory.appendingPathComponent("enrollment.json")
        let turns: [(Double, Double, String)] = [
            (0, 4, "A"), (119, 2, "A"), (121, 2, "B"), (123, 0.7, "A"),
            (124, 0.69, "A"), (125, 1, "A"), (125.9, 0.1, "B"),
            (126, 0.4, "A"), (126.2, 0.4, "A")
        ]
        try turns.map { "SPEAKER synthetic 1 \($0.0) \($0.1) <NA> <NA> \($0.2) <NA> <NA>" }
            .joined(separator: "\n").write(to: truth, atomically: true, encoding: .utf8)
        let replay = try ReplayEnrollment(environment: ["RESONA_ENROLLMENT_RTTM": truth.path])!
        let center: [Float] = [0.5, 0.5, 0.5, 0.5]
        let training = [
            window(0, 1, [1, 0, 0, 0]), window(1, 2, [0, 1, 0, 0]),
            window(2, 3, [0, 0, 1, 0]), window(3, 4, [0, 0, 0, 1]),
            window(0.5, 1.5, center), window(119.5, 120.5, center)
        ]
        let probes = [
            window(120, 121, center), window(120.25, 121, center),
            window(121, 122, center), window(122, 123, [1, 0, 0, 0]),
            window(123, 124, center), window(124, 125, center),
            window(125, 126, center), window(126, 127, center)
        ]
        try replay.writeReport(windows: Array((training + probes).reversed()), to: output)
        let report = try JSONSerialization.jsonObject(with: Data(contentsOf: output)) as! [String: Any]
        precondition(report["registeredSpeakers"] as? Int == 1)
        precondition(report["enrollmentSamples"] as? Int == 4)
        precondition(report["registeredEvaluationWindows"] as? Int == 3)
        precondition(report["unregisteredEvaluationWindows"] as? Int == 2)
        precondition(report["baseline"] as? [String: Int] == [
            "registeredCorrect": 3, "registeredMisidentified": 0, "registeredRejected": 0,
            "unregisteredAccepted": 1, "unregisteredRejected": 1
        ])
        precondition(report["candidate"] as? [String: Int] == [
            "registeredCorrect": 0, "registeredMisidentified": 0, "registeredRejected": 3,
            "unregisteredAccepted": 0, "unregisteredRejected": 2
        ])
        for (windows, expected) in [(probes, "no valid enrollment"), (training, "no valid evaluation")] {
            do {
                try replay.writeReport(windows: windows, to: output)
                preconditionFailure("expected \(expected)")
            } catch {
                precondition(error.localizedDescription.contains(expected))
            }
        }
        print("Synthetic enrollment regression passed")
    }

    private static func window(_ start: Double, _ end: Double, _ embedding: [Float]) -> SpeakerWindow {
        SpeakerWindow(track: .system, start: start, end: end, embedding: embedding)
    }
}
