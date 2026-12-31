import Foundation

private struct FakeReply: Sendable {
    let chunks: [String]
    let final: String
    let delayNanoseconds: UInt64
    let fails: Bool
}

private final class FakeStreamingLLM: LLMChatClient, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [FakeReply] = []
    private var calls = 0

    var isConfigured: Bool { true }
    var modelName: String { "integration-fake" }

    func enqueue(_ reply: FakeReply) {
        lock.lock()
        replies.append(reply)
        lock.unlock()
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    private func takeReply() -> FakeReply {
        lock.lock()
        calls += 1
        let reply = replies.isEmpty
            ? FakeReply(chunks: ["fallback"], final: "fallback", delayNanoseconds: 0, fails: false)
            : replies.removeFirst()
        lock.unlock()
        return reply
    }

    func chat(system: String, user: String, temperature: Double) async throws -> String {
        let reply = takeReply()
        if reply.fails { throw IntegrationFakeError.failed }
        return reply.final
    }

    func chatStream(
        system: String,
        user: String,
        temperature: Double,
        onDelta: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let reply = takeReply()
        for chunk in reply.chunks {
            if reply.delayNanoseconds > 0 {
                do {
                    try await Task.sleep(nanoseconds: reply.delayNanoseconds)
                } catch {
                    // Deliberately finish the fake response after cancellation so
                    // the real writeback gate sees a late stream completion.
                    try? await Task.sleep(nanoseconds: reply.delayNanoseconds)
                }
            }
            onDelta(chunk)
        }
        if reply.fails { throw IntegrationFakeError.failed }
        return reply.final
    }
}

private enum IntegrationFakeError: Error {
    case failed
}

@MainActor
private final class FakeAgentService: IntelligenceAgentService {
    let client: FakeStreamingLLM

    init(client: FakeStreamingLLM) {
        self.client = client
    }

    private func stream(_ onPartial: (@Sendable (String) -> Void)?) async throws -> String {
        try await client.chatStream(
            system: "integration",
            user: "integration",
            temperature: 0,
            onDelta: { delta in onPartial?(delta) }
        )
    }

    func executeCopilot(
        question: String,
        contextSegments: [Segment],
        recordingID: String?,
        history: [(question: String, answer: String)],
        onPartial: (@Sendable (String) -> Void)?
    ) async throws -> LiveSproutItem {
        let answer = try await stream(onPartial)
        return LiveSproutItem(
            title: question,
            answer: answer,
            sources: [],
            isCopilotAnswer: true
        )
    }

    func executeRecordingQA(
        question: String,
        recording: Recording,
        segments: [Segment],
        screenTexts: [ScreenTextEntry],
        history: [(question: String, answer: String)],
        onPartial: (@Sendable (String) -> Void)?
    ) async throws -> (answer: String, modelLabel: String) {
        (try await stream(onPartial), client.modelName)
    }

    func executeLibraryQA(
        question: String,
        candidates: [(recording: Recording, segments: [Segment], insight: Insight?, minutes: String)],
        history: [(question: String, answer: String)],
        onPartial: (@Sendable (String) -> Void)?
    ) async throws -> (answer: String, modelLabel: String) {
        (try await stream(onPartial), client.modelName)
    }
}

@MainActor
private final class IntegrationRunner {
    private var checks = 0
    private var failures: [String] = []

    private func check(_ condition: Bool, _ message: String) {
        checks += 1
        if !condition { failures.append(message) }
    }

    private func waitUntil(
        timeoutNanoseconds: UInt64 = 2_000_000_000,
        _ predicate: @escaping @MainActor () -> Bool
    ) async {
        let started = DispatchTime.now().uptimeNanoseconds
        while !predicate() {
            if DispatchTime.now().uptimeNanoseconds - started > timeoutNanoseconds { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func waitForCall(_ count: Int, client: FakeStreamingLLM) async {
        await waitUntil { client.callCount >= count }
    }

    func run() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("resona-intelligence-integration-\(UUID().uuidString)", isDirectory: true)
        let recordingsRoot = root.appendingPathComponent("recordings", isDirectory: true)
        let legacyRoot = root.appendingPathComponent("meetings", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let recordingStore = RecordingStore(rootURL: recordingsRoot, legacyRootURL: legacyRoot)
        let created = try recordingStore.create(kind: .meeting, title: "集成测试录音")
        var recording = created.recording
        recording.endedAt = Date()
        let segment = Segment(
            track: .mic, start: 0, end: 1, language: "zh",
            rawText: "集成测试内容", text: "集成测试内容")
        try recordingStore.save(recording: recording, segments: [segment], in: created.directory)

        let settings = AppSettings()
        let library = LibraryStore(store: recordingStore, settings: settings)
        library.recordings = [recording]
        library.selectedRecordingID = recording.id
        library.selectedSegments = [segment]
        let eventBus = ResonaEventBus()
        let fakeLLM = FakeStreamingLLM()
        let fakeAgent = FakeAgentService(client: fakeLLM)
        let intelligence = IntelligenceStore(
            settings: settings,
            library: library,
            store: recordingStore,
            eventBus: eventBus,
            llmClient: fakeLLM,
            fastLLMClient: fakeLLM,
            agentService: fakeAgent,
            dataRootURL: root
        )
        intelligence.liveRecordingIDProvider = { recording.id }
        intelligence.liveSegmentsProvider = { [segment] }

        try await testLibraryQA(
            intelligence: intelligence,
            fakeLLM: fakeLLM,
            recording: recording,
            recordingStore: recordingStore,
            directory: created.directory
        )
        try await testCopilot(
            intelligence: intelligence,
            fakeLLM: fakeLLM,
            recording: recording,
            recordingStore: recordingStore,
            directory: created.directory
        )
        try await testPetChat(
            intelligence: intelligence,
            fakeLLM: fakeLLM,
            root: root
        )

        if failures.isEmpty {
            print("All \(checks) IntelligenceStore integration checks passed.")
        } else {
            print("\(failures.count)/\(checks) IntelligenceStore integration checks FAILED: \(failures.joined(separator: "; "))")
            throw IntegrationFailure.failed
        }
    }

    private func testLibraryQA(
        intelligence: IntelligenceStore,
        fakeLLM: FakeStreamingLLM,
        recording: Recording,
        recordingStore: RecordingStore,
        directory: URL
    ) async throws {
        let fileURL = intelligence.libraryQAFileURL
        intelligence.qaScopeAll = true
        intelligence.qaQuestion = "旧问题"
        fakeLLM.enqueue(FakeReply(chunks: ["旧 partial", "旧 final"], final: "旧 final", delayNanoseconds: 120_000_000, fails: false))
        intelligence.askLibraryQuestion()
        await waitForCall(1, client: fakeLLM)
        intelligence.cancelTask(.questionAnswer)
        try? await Task.sleep(nanoseconds: 350_000_000)
        check(intelligence.streamingQAAnswer == nil, "Library QA late partial does not update UI")
        check(!FileManager.default.fileExists(atPath: fileURL.path), "Library QA stale stream does not create disk artifact")

        intelligence.qaQuestion = "当前问题"
        fakeLLM.enqueue(FakeReply(chunks: ["当前 partial", "当前最终"], final: "当前最终", delayNanoseconds: 0, fails: false))
        intelligence.askLibraryQuestion()
        await waitUntil { intelligence.state(for: .questionAnswer) == .done }
        let entries = (try? Data(contentsOf: fileURL)).flatMap {
            try? RecordingStore.decoder().decode([QAEntry].self, from: $0)
        } ?? []
        check(entries.count == 1 && entries[0].answer == "当前最终", "Library QA current result writes once")
        check(!entries.contains { $0.answer.contains("旧") }, "Library QA disk write excludes stale result")

        intelligence.qaQuestion = "superseded old"
        fakeLLM.enqueue(FakeReply(chunks: ["superseded partial"], final: "superseded old", delayNanoseconds: 120_000_000, fails: false))
        intelligence.askLibraryQuestion()
        await waitForCall(3, client: fakeLLM)
        intelligence.cancelTask(.questionAnswer)
        intelligence.qaQuestion = "superseding current"
        fakeLLM.enqueue(FakeReply(chunks: ["superseding current"], final: "superseding current", delayNanoseconds: 0, fails: false))
        intelligence.askLibraryQuestion()
        await waitUntil { intelligence.state(for: .questionAnswer) == .done }
        try? await Task.sleep(nanoseconds: 300_000_000)
        let supersededEntries = (try? Data(contentsOf: fileURL)).flatMap {
            try? RecordingStore.decoder().decode([QAEntry].self, from: $0)
        } ?? []
        check(supersededEntries.count == 2, "Library QA supersede writes only current final")
        check(!supersededEntries.contains { $0.answer == "superseded old" }, "Library QA superseded final is discarded")
        _ = recording
        _ = recordingStore
        _ = directory
    }

    private func testCopilot(
        intelligence: IntelligenceStore,
        fakeLLM: FakeStreamingLLM,
        recording: Recording,
        recordingStore: RecordingStore,
        directory: URL
    ) async throws {
        intelligence.beginSession()
        fakeLLM.enqueue(FakeReply(chunks: ["旧 Copilot partial", "旧 Copilot final"], final: "旧 Copilot final", delayNanoseconds: 120_000_000, fails: false))
        intelligence.askCopilot(
            question: "旧 Copilot",
            contextSegments: intelligence.library.selectedSegments,
            recordingID: recording.id
        )
        await waitForCall(4, client: fakeLLM)
        intelligence.beginSession()
        try? await Task.sleep(nanoseconds: 350_000_000)
        check(intelligence.streamingCopilotAnswer == nil, "Copilot stale partial does not update current session")
        check(!intelligence.liveSprouts.contains { $0.answer.contains("旧 Copilot") }, "Copilot stale final does not update sprouts")
        check(!recordingStore.loadQAs(in: directory).contains { $0.answer.contains("旧 Copilot") }, "Copilot stale final does not write recording QA")

        fakeLLM.enqueue(FakeReply(chunks: ["当前 Copilot"], final: "当前 Copilot", delayNanoseconds: 0, fails: false))
        intelligence.askCopilot(
            question: "当前 Copilot",
            contextSegments: intelligence.library.selectedSegments,
            recordingID: recording.id
        )
        await waitUntil { intelligence.state(for: .copilot) == .done }
        check(intelligence.liveSprouts.contains { $0.answer == "当前 Copilot" }, "Copilot current final updates session state")
        check(recordingStore.loadQAs(in: directory).contains { $0.answer == "当前 Copilot" }, "Copilot current final writes recording QA")
    }

    private func testPetChat(
        intelligence: IntelligenceStore,
        fakeLLM: FakeStreamingLLM,
        root: URL
    ) async throws {
        intelligence.syncPetChatContext("context-A")
        fakeLLM.enqueue(FakeReply(chunks: ["旧 Pet partial"], final: "旧 Pet assistant", delayNanoseconds: 120_000_000, fails: false))
        _ = intelligence.askPetChat(
            question: "旧 Pet",
            contextSegments: [],
            recordingID: nil,
            attachedScreenEntry: nil,
            contextKey: "context-A"
        )
        await waitForCall(5, client: fakeLLM)
        intelligence.syncPetChatContext("context-B")
        try? await Task.sleep(nanoseconds: 350_000_000)
        check(!intelligence.petChatMessages.contains { $0.text.contains("旧 Pet") }, "Pet Chat stale assistant does not update current context")
        let historyAfterCancel = (try? Data(contentsOf: root.appendingPathComponent("pet-chat-history.json"))).flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        } ?? [:]
        let historyText = String(describing: historyAfterCancel)
        check(!historyText.contains("旧 Pet assistant"), "Pet Chat stale assistant is absent from history disk")

        fakeLLM.enqueue(FakeReply(chunks: ["当前 Pet"], final: "当前 Pet assistant", delayNanoseconds: 0, fails: false))
        _ = intelligence.askPetChat(
            question: "当前 Pet",
            contextSegments: [],
            recordingID: nil,
            attachedScreenEntry: nil,
            contextKey: "context-B"
        )
        await waitUntil { intelligence.state(for: .petChat) == .done }
        check(intelligence.petChatMessages.contains { $0.role == .assistant && $0.text == "当前 Pet assistant" }, "Pet Chat current assistant writes UI state")
        let currentHistory = String(
            data: (try? Data(contentsOf: root.appendingPathComponent("pet-chat-history.json"))) ?? Data(),
            encoding: .utf8
        ) ?? ""
        check(currentHistory.contains("当前 Pet assistant"), "Pet Chat current assistant writes history disk")

        // Active desktop-automation stream migration across attached windows (e.g. WeChat -> Chrome)
        // must preserve the active runID, carry the prompt, and commit the final reply cleanly.
        let migratedRunID = intelligence.beginPetChatStream(contextKey: "WeChat#101")
        intelligence.appendPetChatUserMessage("帮我找神经网络视频并汇总", contextKey: "WeChat#101")
        let stepID = intelligence.startPetChatStep(kind: .action, title: "打开B站搜索", runID: migratedRunID)
        intelligence.migrateActivePetChatContext(to: "Google Chrome#202")
        check(intelligence.activePetChatRunID == migratedRunID, "Pet Chat migration preserves active runID")
        check(intelligence.petChatMessages.contains { $0.role == .user && $0.text == "帮我找神经网络视频并汇总" },
              "Pet Chat migration carries active prompt to target window drawer")
        intelligence.updatePetChatStreaming("神经网络核心要点...", runID: migratedRunID, contextKey: "Google Chrome#202")
        check(intelligence.streamingPetChatAnswer == "神经网络核心要点...",
              "Pet Chat migration keeps streaming updates active under target window context")
        intelligence.completePetChatStep(id: stepID, status: .done, runID: migratedRunID)
        intelligence.appendPetChatAssistantMessage("已完成B站打开与技术汇总", contextKey: "Google Chrome#202", runID: migratedRunID)
        check(intelligence.petChatMessages.contains { $0.role == .assistant && $0.text == "已完成B站打开与技术汇总" },
              "Pet Chat migration commits final assistant answer in target window drawer")
    }
}

private enum IntegrationFailure: Error {
    case failed
}

@main
struct IntelligenceIntegrationTests {
    static func main() async {
        do {
            try await IntegrationRunner().run()
        } catch {
            exit(1)
        }
    }
}
