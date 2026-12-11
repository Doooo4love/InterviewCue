import Foundation
import Testing
@testable import InterviewCue

@Suite("InterviewCue Deterministic Stress & Lifecycle Tests", .serialized)
struct StressLogicTests {

    @MainActor
    private func waitUntil(timeout: TimeInterval, condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }

    // 1. parseAgyModelList
    @Test("parseAgyModelList parses real agy models output and skips header")
    func parseAgyModelListRealFormat() {
        let sample = """
        Fetching available models...
        gemini-4-neon-high\tGemini 4 Neon (High)
        gemini-4-hydrogen-low\tGemini 4 Hydrogen (Low)
        claude-sonnet-5-5-low\tClaude Sonnet 5.5 (Low)

        """
        let parsed = AgentBridge.parseAgyModelList(sample)
        #expect(parsed == ["gemini-4-neon-high", "gemini-4-hydrogen-low", "claude-sonnet-5-5-low"])
    }

    // 2. chooseAgyModel
    @Test("chooseAgyModel handles removed models, empty lists, valid models, and exclusions")
    func chooseAgyModelRules() {
        let available = ["gemini-4-neon-low", "gemini-4-carbon-low", "gemini-4-hydrogen-low", "claude-sonnet-5-5-low"]

        let removed = AgentBridge.chooseAgyModel(requested: "gemini-3.8-flash-low", available: available)
        #expect(removed.model == "gemini-4-hydrogen-low")
        #expect(removed.fallbackFrom == "gemini-3.8-flash-low")

        let emptyList = AgentBridge.chooseAgyModel(requested: "gemini-3.8-flash-low", available: [])
        #expect(emptyList.model == "gemini-3.8-flash-low")
        #expect(emptyList.fallbackFrom == nil)

        let valid = AgentBridge.chooseAgyModel(requested: "gemini-4-neon-low", available: available)
        #expect(valid.model == "gemini-4-neon-low")
        #expect(valid.fallbackFrom == nil)

        let excluded = AgentBridge.chooseAgyModel(
            requested: "gemini-4-hydrogen-low",
            available: available,
            excluding: ["gemini-4-hydrogen-low"]
        )
        #expect(excluded.model == "gemini-4-neon-low")
        #expect(excluded.fallbackFrom == "gemini-4-hydrogen-low")
    }

    // 3. Ask during warm-up (single-flight)
    @MainActor
    @Test("Asking a question while warming up reuses the single warm-up daemon")
    func askDuringWarmUpSingleFlight() async throws {
        let harness = try FakeAgyHarness()
        defer { harness.cleanup() }
        try harness.setControl("warm_delay", value: "1.0")

        let bridge = AgentBridge()
        bridge.timeouts = harness.makeFastTimeouts()
        defer { bridge.stopSession() }

        let settings = harness.makeSettings()
        let warmTask = Task { @MainActor in
            await bridge.warmUp(with: settings)
        }
        try? await Task.sleep(nanoseconds: 100_000_000)

        let exchange = try await bridge.askQuestion(
            "请介绍一下你主导的项目",
            settings: settings,
            recentHistory: [],
            onDelta: nil
        )
        await warmTask.value

        #expect(exchange.answer.contains("我之前"))
        #expect(harness.spawnLines().count == 1)
    }

    // 4. Hang timeout + recovery
    @MainActor
    @Test("Hanging turn times out quickly and next question succeeds after re-warm")
    func hangTimesOutAndNextQuestionSucceeds() async throws {
        let harness = try FakeAgyHarness()
        defer { harness.cleanup() }

        let bridge = AgentBridge()
        bridge.timeouts = harness.makeFastTimeouts()
        defer { bridge.stopSession() }

        let settings = harness.makeSettings()
        await bridge.warmUp(with: settings)
        try harness.setControl("mode", value: "hang-once")

        let started = Date()
        var threwTimeout = false
        do {
            _ = try await bridge.askQuestion("Tell me about your leadership experience", settings: settings, recentHistory: [])
        } catch let err as AgentBridgeError {
            if case .timeout = err {
                threwTimeout = true
            }
        }
        let elapsed = Date().timeIntervalSince(started)
        #expect(threwTimeout == true)
        #expect(elapsed < 4.5)

        let next = try await bridge.askQuestion("Tell me about a project you led", settings: settings, recentHistory: [])
        #expect(next.answer.contains("In my last role"))
    }

    // 5. Crash mid-turn auto-retry
    @MainActor
    @Test("Mid-turn daemon crash transparently respawns and succeeds")
    func crashMidTurnAutoRetries() async throws {
        let harness = try FakeAgyHarness()
        defer { harness.cleanup() }

        let bridge = AgentBridge()
        bridge.timeouts = harness.makeFastTimeouts()
        defer { bridge.stopSession() }

        let settings = harness.makeSettings()
        await bridge.warmUp(with: settings)
        try harness.setControl("mode", value: "crash-once")

        let exchange = try await bridge.askQuestion("讲讲你的架构设计经验", settings: settings, recentHistory: [])
        #expect(exchange.answer.contains("负责过"))
        #expect(harness.spawnLines().count == 2)
    }

    // 6. Cancel mid-stream without killing daemon
    @MainActor
    @Test("Cancelling mid-stream drains turn and keeps the warm daemon alive")
    func cancelMidStreamKeepsDaemonAlive() async throws {
        let harness = try FakeAgyHarness()
        defer { harness.cleanup() }
        try harness.setControl("chunk_delay", value: "0.5")

        let bridge = AgentBridge()
        bridge.timeouts = harness.makeFastTimeouts()
        defer { bridge.stopSession() }

        let settings = harness.makeSettings()
        await bridge.warmUp(with: settings)

        let askTask = Task { @MainActor in
            _ = try? await bridge.askQuestion("Tell me about a complex bug", settings: settings, recentHistory: [])
        }
        try? await Task.sleep(nanoseconds: 600_000_000)
        bridge.cancelCurrentGeneration()
        await askTask.value

        let followUp = try await bridge.askQuestion("讲讲你对高并发的理解", settings: settings, recentHistory: [])
        #expect(followUp.answer.contains("这个项目"))
        #expect(harness.spawnLines().count == 1)
    }

    // 7. Invalid model auto-fallback
    @MainActor
    @Test("Invalid model falls back automatically via agy models list")
    func invalidModelFallsBackAutomatically() async throws {
        let harness = try FakeAgyHarness()
        defer { harness.cleanup() }

        let bridge = AgentBridge()
        bridge.timeouts = harness.makeFastTimeouts()
        defer { bridge.stopSession() }

        let settings = harness.makeSettings(modelName: "bad-model")
        await bridge.warmUp(with: settings)

        guard case .ready(let info) = bridge.state else {
            Issue.record("Expected .ready after fallback, got \(bridge.state.statusText)")
            return
        }
        #expect(info.contains("good-low"))
        #expect(bridge.modelFallbackNotice?.contains("good-low") == true)

        let ex = try await bridge.askQuestion("Tell me about yourself", settings: settings, recentHistory: [])
        #expect(ex.answer.contains("In my last role"))
    }

    // 8. ViewModel queue & interjection merge
    @MainActor
    @Test("AppViewModel queues and merges interjections without overwriting active answer")
    func viewModelQueuesAndMergesInterjections() async throws {
        let harness = try FakeAgyHarness()
        defer { harness.cleanup() }
        try harness.setControl("chunk_delay", value: "0.4")

        let storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InterviewCueVMQueue-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: storeDir) }

        let store = ContextStore(storageDirectory: storeDir)
        store.settings = harness.makeSettings()
        let bridge = AgentBridge()
        bridge.timeouts = harness.makeFastTimeouts()
        defer { bridge.stopSession() }

        let vm = AppViewModel(
            contextStore: store,
            agentBridge: bridge,
            audioService: AudioTranscriptionService(),
            hotkeyManager: HotkeyManager()
        )
        await bridge.warmUp(with: store.settings)

        vm.submitQuestion("请介绍你的第一个项目")
        let gotFirstDelta = await waitUntil(timeout: 5.0) {
            vm.feed.first?.answer.isEmpty == false
        }
        #expect(gotFirstDelta == true)

        vm.submitQuestion("顺便讲讲你们的监控体系")
        try? await Task.sleep(nanoseconds: 200_000_000)
        vm.submitQuestion("还有报警收敛怎么做")

        let allDone = await waitUntil(timeout: 12.0) {
            vm.feed.count == 2 && vm.feed.allSatisfy { $0.status == .done }
        }
        #expect(allDone == true)
        #expect(vm.feed.count == 2)
        #expect(vm.feed[0].answer == "我之前负责过这个项目。")
        #expect(vm.feed[1].question.contains("顺便讲讲你们的监控体系"))
        #expect(vm.feed[1].question.contains("还有报警收敛怎么做"))
        #expect(vm.feed[1].status == .done)
    }

    // 9. ViewModel merge window for split questions
    @MainActor
    @Test("AppViewModel merges split question within 4s window before first token")
    func viewModelMergesSplitQuestionBeforeFirstToken() async throws {
        let harness = try FakeAgyHarness()
        defer { harness.cleanup() }
        try harness.setControl("first_delay", value: "1.5")

        let storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InterviewCueVMMerge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: storeDir) }

        let store = ContextStore(storageDirectory: storeDir)
        store.settings = harness.makeSettings()
        let bridge = AgentBridge()
        bridge.timeouts = harness.makeFastTimeouts()
        defer { bridge.stopSession() }

        let vm = AppViewModel(
            contextStore: store,
            agentBridge: bridge,
            audioService: AudioTranscriptionService(),
            hotkeyManager: HotkeyManager()
        )
        await bridge.warmUp(with: store.settings)

        vm.submitQuestion("你能讲讲")
        try? await Task.sleep(nanoseconds: 300_000_000)
        vm.submitQuestion("你最有挑战的项目吗")

        let done = await waitUntil(timeout: 10.0) {
            vm.feed.count == 1 && vm.feed[0].status == .done
        }
        #expect(done == true)
        #expect(vm.feed.count == 1)
        #expect(vm.feed[0].question.contains("你能讲讲"))
        #expect(vm.feed[0].question.contains("你最有挑战的项目吗"))
    }

    // 10. ViewModel cancel keeps partial and proceeds to queued question
    @MainActor
    @Test("AppViewModel cancel keeps partial answer and still answers queued question")
    func viewModelCancelKeepsPartialAndRunsQueued() async throws {
        let harness = try FakeAgyHarness()
        defer { harness.cleanup() }
        try harness.setControl("chunk_delay", value: "0.4")

        let storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InterviewCueVMCancel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: storeDir) }

        let store = ContextStore(storageDirectory: storeDir)
        store.settings = harness.makeSettings()
        let bridge = AgentBridge()
        bridge.timeouts = harness.makeFastTimeouts()
        defer { bridge.stopSession() }

        let vm = AppViewModel(
            contextStore: store,
            agentBridge: bridge,
            audioService: AudioTranscriptionService(),
            hotkeyManager: HotkeyManager()
        )
        await bridge.warmUp(with: store.settings)

        vm.submitQuestion("请讲一下你的微服务架构")
        let gotPartial = await waitUntil(timeout: 5.0) {
            vm.feed.first?.answer.isEmpty == false
        }
        #expect(gotPartial == true)

        vm.submitQuestion("那数据库分库分表怎么做的")
        vm.cancelCurrentGeneration()

        let finished = await waitUntil(timeout: 12.0) {
            vm.feed.count == 2 && vm.feed[1].status == .done
        }
        #expect(finished == true)
        #expect(vm.feed[0].status == .interrupted)
        #expect(!vm.feed[0].answer.isEmpty)
        #expect(vm.feed[1].status == .done)
        #expect(!vm.feed[1].answer.isEmpty)
    }

    // 11. Filler filter
    @Test("isMeaningfulQuestionSegment rejects short fillers and accepts real questions")
    func meaningfulQuestionSegmentFilter() {
        #expect(AudioTranscriptionService.isMeaningfulQuestionSegment("嗯嗯好的") == false)
        #expect(AudioTranscriptionService.isMeaningfulQuestionSegment("OK right") == false)
        #expect(AudioTranscriptionService.isMeaningfulQuestionSegment("对对对") == false)
        #expect(AudioTranscriptionService.isMeaningfulQuestionSegment("Okay.") == false)

        #expect(AudioTranscriptionService.isMeaningfulQuestionSegment("你能介绍一下你自己吗") == true)
        #expect(AudioTranscriptionService.isMeaningfulQuestionSegment("Tell me about yourself") == true)
        #expect(AudioTranscriptionService.isMeaningfulQuestionSegment("讲讲你的项目经历") == true)
    }

    // 12. Environment sanitization for GUI launch / stale sandbox proxy
    @Test("augmentedEnvironment strips dead localhost proxy, missing CA cert, and leaked host vars")
    func augmentedEnvironmentSanitizesDeadProxyAndCerts() {
        let dirtyEnv: [String: String] = [
            "HOME": NSHomeDirectory(),
            "PATH": "/usr/bin:/bin",
            "HTTPS_PROXY": "http://127.0.0.1:59991",
            "HTTP_PROXY": "http://127.0.0.1:59991",
            "SSL_CERT_FILE": "/nonexistent/proxy_cert_dead.pem",
            "GRPC_DEFAULT_SSL_ROOTS_FILE_PATH": "/nonexistent/proxy_cert_dead.pem",
            "AGY_BUNDLE_MACOS": "/Applications/Antigravity.app",
            "ANTIGRAVITY_APP_DATA_DIR": "/tmp/leaked",
            "PLUGIN_ROOT": "/tmp/plugin"
        ]

        let clean = AgentBridge.augmentedEnvironment(customBinaryPath: "", baseEnvironment: dirtyEnv)
        #expect(clean["SSL_CERT_FILE"] == nil)
        #expect(clean["GRPC_DEFAULT_SSL_ROOTS_FILE_PATH"] == nil)
        #expect(clean["AGY_BUNDLE_MACOS"] == nil)
        #expect(clean["ANTIGRAVITY_APP_DATA_DIR"] == nil)
        #expect(clean["PLUGIN_ROOT"] == nil)
        #expect(clean["HTTPS_PROXY"] != "http://127.0.0.1:59991")
        #expect(clean["HTTP_PROXY"] != "http://127.0.0.1:59991")
        #expect((clean["NO_PROXY"] ?? "").contains("127.0.0.1"))
        #expect((clean["PATH"] ?? "").contains(".local/bin"))
    }
}
