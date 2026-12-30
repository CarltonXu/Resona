import Darwin
import Foundation

extension RecordingStability {
    static func commitTests(in root: URL) throws {
        let first = Span(frames: rate, tone: 410)
        let second = Span(frames: rate, tone: 760)
        let silence = Span(frames: rate / 2, tone: 0)

        let mic = try folder("timed-mic", in: root)
        let target = mic.appendingPathComponent("mic.m4a")
        let part = mic.appendingPathComponent("mic-part2.m4a")
        let broken = mic.appendingPathComponent("mic-part3.m4a")
        try fixture(target, [first])
        try fixture(part, [second])
        let damaged = Data("unfinished mic part".utf8)
        try damaged.write(to: broken)
        let inputs: [MicPartMerger.TimedPart] = [
            .init(url: target, startOffset: 0), .init(url: part, startOffset: 1.5), .init(url: broken, startOffset: 2.5),
        ]
        try MicPartMerger.finalize(timedParts: inputs, into: target)
        let committed = try AudioFileCommit.Identity.read(target)
        try MicPartMerger.finalize(timedParts: inputs, into: target)
        try expect(try AudioFileCommit.Identity.read(target) == committed, "Repeated mic finalize changed the target")
        try verify(target, spans: [first, silence, second])
        try expect(!files.fileExists(atPath: part.path), "Mic source was not cleaned")
        try expect(try Data(contentsOf: mic.appendingPathComponent("quarantined-broken-parts/mic-part3.m4a")) == damaged, "Broken mic part was not preserved")

        let sole = try folder("sole-mic", in: root)
        let soleSource = sole.appendingPathComponent("mic-part2.m4a")
        let soleTarget = sole.appendingPathComponent("mic.m4a")
        try fixture(soleSource, [second])
        let soleBytes = try Data(contentsOf: soleSource)
        try MicPartMerger.finalize(timedParts: [.init(url: soleSource, startOffset: 8)], into: soleTarget)
        try expect(try Data(contentsOf: soleTarget) == soleBytes, "Sole mic part was re-encoded or moved out of place")
        try verify(soleTarget, spans: [second])

        let legacy = try folder("legacy-mic", in: root)
        let legacyMerge = legacy.appendingPathComponent("mic-merged.m4a")
        let legacyPart = legacy.appendingPathComponent("mic-part2.m4a")
        let legacyTarget = legacy.appendingPathComponent("mic.m4a")
        try fixture(legacyMerge, [first, second])
        try fixture(legacyPart, [second])
        let legacyInputs: [MicPartMerger.TimedPart] = [.init(url: legacyPart, startOffset: -1)]
        try MicPartMerger.finalize(timedParts: legacyInputs, into: legacyTarget)
        try MicPartMerger.finalize(timedParts: legacyInputs, into: legacyTarget)
        try verify(legacyTarget, spans: [first, second])
        try expect(!files.fileExists(atPath: legacyMerge.path) && !files.fileExists(atPath: legacyPart.path), "Legacy mic cleanup did not finish")
        try verify(legacy.appendingPathComponent("quarantined-unverified-mic-parts/mic-part2.m4a"), spans: [second])

        let shortLegacy = try folder("legacy-mic-too-short", in: root)
        let shortMerge = shortLegacy.appendingPathComponent("mic-merged.m4a")
        let longPart = shortLegacy.appendingPathComponent("mic-part2.m4a")
        let longTarget = shortLegacy.appendingPathComponent("mic.m4a")
        try fixture(shortMerge, [first])
        try fixture(longPart, [first, second])
        try MicPartMerger.finalize(timedParts: [.init(url: longPart, startOffset: -1)], into: longTarget)
        try verify(longTarget, spans: [first, second])
        try verify(shortLegacy.appendingPathComponent("quarantined-unverified-mic-parts/mic-merged.m4a"), spans: [first])

        let resampled = root.appendingPathComponent("resampled.m4a")
        try fixture(resampled, [Span(frames: rate * 2, tone: 570)], sampleRate: rate * 2)
        try verify(resampled, spans: [Span(frames: rate, tone: 570)], tolerance: 1_024)

        try interruptedCommits(in: root, first: first, second: second)
        try legacyCheckpoints(in: root, first: first, second: second)
        try untrustedRecords(in: root, span: first)
        try truncatedCommit(in: root, first: first, second: second)
    }

    static func truncatedCommit(in root: URL, first: Span, second: Span) throws {
        let directory = try folder("truncated-commit", in: root)
        let target = directory.appendingPathComponent("mic.m4a")
        let part = directory.appendingPathComponent("mic-part2.m4a")
        let other = directory.appendingPathComponent("mic-part3.m4a")
        try fixture(part, [first])
        try fixture(other, [second])
        let transaction = AudioFileCommit(target: target, sourceDirectory: directory, kind: .micParts)
        try transaction.prepare(removing: [part, other]) { staged in
            try MicPartMerger.merge(parts: [part, other], into: staged)
        }
        try expect(rename(transaction.stagedURL.path, target.path) == 0, "Cannot simulate rename before truncating")
        let inode = try AudioFileCommit.Identity.read(target)
        let shorter = try Data(contentsOf: part)
        let file = try FileHandle(forWritingTo: target)
        try file.truncate(atOffset: 0)
        try file.write(contentsOf: shorter)
        try file.close()
        try expect(try AudioFileCommit.Identity.read(target) == inode, "Test did not truncate the same inode")
        try verify(target, spans: [first])
        try expectFailure("Readable truncated output was accepted") { try MicPartMerger.finalize(timedParts: [], into: target) }
        try verify(part, spans: [first])
        try verify(other, spans: [second])
        try expect(files.fileExists(atPath: directory.appendingPathComponent(".mic.m4a.micParts.json").path), "Truncation discarded the recovery record")
    }

    static func legacyCheckpoints(in root: URL, first: Span, second: Span) throws {
        let directory = try folder("legacy-checkpoints", in: root)
        for prefix in ["system", "mic", "mic-part2"] {
            let target = directory.appendingPathComponent("\(prefix).m4a")
            let legacy = directory.appendingPathComponent("\(prefix)-ckpt-merged.m4a")
            try fixture(legacy, [first, second])
            let identity = try AudioFileCommit.Identity.read(legacy)
            try expect(try CheckpointM4AAudioWriter.finalizeCheckpoints(in: directory, prefix: prefix, into: target,
                                                                        quarantineCorrupted: true), "Lone \(prefix) legacy merge not recovered")
            try expect(try AudioFileCommit.Identity.read(target) == identity, "Legacy \(prefix) audio was re-encoded")
            try expect(!files.fileExists(atPath: legacy.path), "Legacy \(prefix) was not cleaned after commit")
            try verify(target, spans: [first, second])
        }

        for useLegacy in [true, false] {
            let mixed = try folder(useLegacy ? "legacy-more-complete" : "checkpoints-more-complete", in: root)
            let target = mixed.appendingPathComponent("system.m4a")
            let legacy = mixed.appendingPathComponent("system-ckpt-merged.m4a")
            let checkpoints = try folder(RollingCheckpointPolicy.checkpointFolderName, in: mixed)
            let chunkName = "system-ckpt-000.m4a"
            let chunk = checkpoints.appendingPathComponent(chunkName)
            try fixture(legacy, useLegacy ? [first, second] : [second])
            try fixture(chunk, useLegacy ? [second] : [first, second])
            let chosen = try AudioFileCommit.Identity.read(useLegacy ? legacy : chunk)
            try expect(try CheckpointM4AAudioWriter.finalizeCheckpoints(in: mixed, prefix: "system", into: target,
                                                                        quarantineCorrupted: true), "No output for mixed legacy recovery")
            try expect(try AudioFileCommit.Identity.read(target) == chosen, "Less complete audio selected for recovery")
            try verify(target, spans: [first, second])
            let isolated = useLegacy ? chunkName : legacy.lastPathComponent
            try verify(mixed.appendingPathComponent("quarantined-unverified-checkpoints/\(isolated)"), spans: [second])
        }
    }

    static func interruptedCommits(in root: URL, first: Span, second: Span) throws {
        let directory = try folder("checkpoint-partial-cleanup", in: root)
        let target = directory.appendingPathComponent("system.m4a")
        let checkpoints = try folder(RollingCheckpointPolicy.checkpointFolderName, in: directory)
        let firstURL = checkpoints.appendingPathComponent("system-ckpt-000.m4a")
        let secondURL = checkpoints.appendingPathComponent("system-ckpt-001.m4a")
        try fixture(firstURL, [first])
        try fixture(secondURL, [second])
        let transaction = AudioFileCommit(target: target, sourceDirectory: checkpoints, kind: .checkpoints(prefix: "system"))
        try transaction.prepare(removing: [firstURL, secondURL]) { staged in
            try MicPartMerger.merge(parts: [firstURL, secondURL], into: staged)
        }
        try expect(rename(transaction.stagedURL.path, target.path) == 0, "Cannot simulate checkpoint rename")
        let committed = try AudioFileCommit.Identity.read(target)
        try files.removeItem(at: firstURL)
        try expect(try CheckpointM4AAudioWriter.finalizeCheckpoints(in: directory, prefix: "system", into: target), "Checkpoint commit not resumed")
        try expect(try AudioFileCommit.Identity.read(target) == committed, "Residual checkpoint overwrote full audio")
        try verify(target, spans: [first, second])
        try expect(!files.fileExists(atPath: checkpoints.path), "Residual checkpoints not cleaned")

        try files.createDirectory(at: checkpoints, withIntermediateDirectories: true)
        try fixture(secondURL, [second])
        let broken = Data("broken checkpoint preserved on clean stop".utf8)
        try broken.write(to: firstURL)
        try expectFailure("Clean stop silently accepted a broken checkpoint") {
            _ = try CheckpointM4AAudioWriter.finalizeCheckpoints(in: directory, prefix: "system", into: target)
        }
        try expect(try AudioFileCommit.Identity.read(target) == committed, "Unrecorded residual changed the target")
        try expect(try Data(contentsOf: directory.appendingPathComponent("quarantined-broken-parts/system-ckpt-000.m4a")) == broken,
                   "Broken checkpoint not preserved")
        try verify(directory.appendingPathComponent("quarantined-unverified-checkpoints/system-ckpt-001.m4a"), spans: [second])

        let mic = try folder("mic-pending-rename", in: root)
        let micTarget = mic.appendingPathComponent("mic.m4a")
        let micPart = mic.appendingPathComponent("mic-part2.m4a")
        try fixture(micTarget, [first])
        try fixture(micPart, [second])
        let micCommit = AudioFileCommit(target: micTarget, sourceDirectory: mic, kind: .micParts)
        try micCommit.prepare(removing: [micPart]) { staged in
            try MicPartMerger.merge(parts: [micTarget, micPart], into: staged)
        }
        try verify(micTarget, spans: [first])
        try verify(micPart, spans: [second])
        try MicPartMerger.finalize(timedParts: [], into: micTarget)
        try verify(micTarget, spans: [first, second])
        try expect(!files.fileExists(atPath: micPart.path), "Pending mic commit not cleaned without inputs")

        let pendingPart = mic.appendingPathComponent("mic-part3.m4a")
        let pendingLast = mic.appendingPathComponent("mic-part4.m4a")
        try fixture(pendingPart, [first])
        try fixture(pendingLast, [second])
        try micCommit.prepare(removing: [pendingPart, pendingLast]) { staged in
            try MicPartMerger.merge(parts: [micTarget, pendingPart, pendingLast], into: staged)
        }
        try expect(rename(micCommit.stagedURL.path, micTarget.path) == 0, "Cannot simulate mic rename")
        try files.removeItem(at: pendingPart)
        try MicPartMerger.finalize(timedParts: [.init(url: pendingLast, startOffset: -1)], into: micTarget)
        try verify(micTarget, spans: [first, second, first, second])
        try expect(!files.fileExists(atPath: pendingLast.path), "Residual mic part not cleaned")
    }

    static func untrustedRecords(in root: URL, span: Span) throws {
        let directory = try folder("untrusted-mic", in: root)
        let target = directory.appendingPathComponent("mic.m4a")
        let part = directory.appendingPathComponent("mic-part2.m4a")
        let unrelated = directory.appendingPathComponent("unrelated.m4a")
        let record = directory.appendingPathComponent(".mic.m4a.micParts.json")
        let transaction = AudioFileCommit(target: target, sourceDirectory: directory, kind: .micParts)
        try fixture(part, [span])
        try fixture(unrelated, [span])
        try transaction.prepare(removing: [part]) { try files.linkItem(at: part, to: $0) }
        let originalRecord = try Data(contentsOf: record)
        guard var object = try JSONSerialization.jsonObject(with: originalRecord) as? [String: Any],
              var entries = object["sources"] as? [[String: Any]] else {
            throw Failure(message: "Cannot set up tampered commit record")
        }
        for name in ["unrelated.m4a", "../unrelated.m4a"] {
            entries[0]["name"] = name
            object["sources"] = entries
            try JSONSerialization.data(withJSONObject: object).write(to: record)
            try expectFailure("Tampered source \(name) was accepted") { try MicPartMerger.finalize(timedParts: [], into: target) }
        }
        try originalRecord.write(to: record)
        let original = directory.appendingPathComponent("original.m4a")
        try files.moveItem(at: part, to: original)
        try files.createSymbolicLink(at: part, withDestinationURL: unrelated)
        try expectFailure("Symlink source was accepted") { try MicPartMerger.finalize(timedParts: [], into: target) }
        try files.removeItem(at: part)
        try files.createDirectory(at: part, withIntermediateDirectories: false)
        let nested = part.appendingPathComponent("keep.m4a")
        try fixture(nested, [span])
        try expectFailure("Directory source was accepted") { try MicPartMerger.finalize(timedParts: [], into: target) }
        try expect(files.fileExists(atPath: nested.path), "Directory source was recursively deleted")
        try files.removeItem(at: part)
        try fixture(part, [span])
        try expectFailure("Replacement inode was accepted") { try MicPartMerger.finalize(timedParts: [], into: target) }
        try expect(files.fileExists(atPath: unrelated.path) && files.fileExists(atPath: part.path)
                   && files.fileExists(atPath: record.path) && !files.fileExists(atPath: target.path), "Invalid recovery modified files")
        try files.removeItem(at: part)
        try files.moveItem(at: original, to: part)
        try MicPartMerger.finalize(timedParts: [], into: target)
        try verify(target, spans: [span])
    }
}
