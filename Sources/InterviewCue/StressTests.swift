import Darwin
import Foundation

// MARK: - Shared Helpers

private enum StressReportHelper {
    static func reportURL(name: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("InterviewCue", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("stress-\(name)-report.md")
    }

    static func writeAndPrint(_ text: String, name: String) {
        let url = reportURL(name: name)
        try? text.write(to: url, atomically: true, encoding: .utf8)
        print(text)
        print("\n[Report saved to: \(url.path)]")
        fflush(stdout)
    }

    static func percentile(_ values: [Int], p: Double) -> Int {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let idx = Int(ceil(p * Double(sorted.count))) - 1
        return sorted[max(0, min(sorted.count - 1, idx))]
    }

    static func cjkCount(_ text: String) -> Int {
        text.unicodeScalars.filter {
            (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value)
        }.count
    }

    static func latinCount(_ text: String) -> Int {
        text.unicodeScalars.filter {
            ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122)
        }.count
    }

    static func englishWordCount(_ text: String) -> Int {
        text.split { $0.isWhitespace || $0.isNewline }.count
    }

    static func hasMarkdownHeading(_ text: String) -> Bool {
        text.components(separatedBy: .newlines).contains { line in
            line.trimmingCharacters(in: .whitespaces).hasPrefix("#")
        }
    }

    static func sampleSettings() -> InterviewSettings {
        var settings = InterviewSettings()
        settings.companyName = "字节跳动 / ByteDance"
        settings.roleTitle = "Senior Backend & AI Infrastructure Engineer"
        settings.interviewRoundNotes = "综合技术面 · 中英双语考察"
        settings.jobDescription = """
        Design high-throughput, low-latency distributed systems, Kafka streaming pipelines, multi-tier caching, and LLM serving infrastructure.
        """
        settings.candidateSummary = """
        我有6年高并发后端与分布式系统研发经验。上一家公司负责推荐引擎网关和分布式缓存架构，主导了多级缓存改造和热点 Key 动态分片，将 P99 延迟从 125ms 降到 18ms，系统可用性提升到 99.99%，峰值 QPS 超过 12 万。
        """
        settings.backend = .agy
        settings.modelName = AgentBackendKind.agy.defaultModel
        return settings
    }
}

// MARK: - Live Agent Stress Test (--stress-test-agent)

@MainActor
public enum AgentStressTestRunner {
    public static func run() async -> Bool {
        var lines: [String] = []
        var hardFailures: [String] = []
        var warnings: [String] = []

        func record(_ line: String) {
            lines.append(line)
            print(line)
            fflush(stdout)
        }

        record("# InterviewCue Agent Stress Test Report")
        record("- Timestamp: \(ISO8601DateFormatter().string(from: Date()))")

        let bridge = AgentBridge()
        bridge.refreshDetectedCLIs()
        record("- Detected agy: `\(bridge.detectedCLIs[.agy] ?? "not found")`")

        defer {
            bridge.stopSession()
        }

        // 1. Removed model fallback check
        record("\n## 1. Removed Model Auto-Fallback (`gemini-3.8-flash-low`)")
        var legacySettings = StressReportHelper.sampleSettings()
        legacySettings.modelName = "gemini-3.8-flash-low"
        let fallbackStart = Date()
        await bridge.warmUp(with: legacySettings)
        let fallbackMs = Int(Date().timeIntervalSince(fallbackStart) * 1000)

        if case .ready(let info) = bridge.state, let notice = bridge.modelFallbackNotice, !notice.isEmpty {
            record("- **PASS**: Fell back cleanly to `\(info)` in \(fallbackMs)ms. Notice: \(notice)")
        } else {
            let msg = "Removed model fallback failed. state=\(bridge.state.statusText), notice=\(bridge.modelFallbackNotice ?? "nil")"
            record("- **FAIL**: \(msg)")
            hardFailures.append("Step 1: \(msg)")
        }

        // 2. Ask during warm-up (single-flight)
        record("\n## 2. Single-Flight Warm-Up (Ask Immediately During Warm-Up)")
        bridge.stopSession()
        var settings = StressReportHelper.sampleSettings()
        if let resolved = bridge.effectiveAgyModel, !resolved.isEmpty {
            settings.modelName = resolved
        }
        let spawnsBeforeWarm = bridge.agySpawnCount
        let warmTask = Task { @MainActor in
            await bridge.warmUp(with: settings)
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        do {
            let ex = try await bridge.askQuestion(
                "请用一句话先简单介绍一下你最近负责的核心系统。",
                settings: settings,
                recentHistory: [],
                onDelta: nil
            )
            await warmTask.value
            let spawnsDelta = bridge.agySpawnCount - spawnsBeforeWarm
            if spawnsDelta == 1 && !ex.answer.isEmpty {
                record("- **PASS**: Answered during warm-up with single spawn (`agySpawnCount` delta=\(spawnsDelta), total=\(ex.latencyMs ?? 0)ms)")
            } else {
                let msg = "Expected 1 spawn, got \(spawnsDelta)"
                record("- **FAIL**: \(msg)")
                hardFailures.append("Step 2: \(msg)")
            }
        } catch {
            await warmTask.value
            let msg = "Ask during warm-up failed: \(error.localizedDescription)"
            record("- **FAIL**: \(msg)")
            hardFailures.append("Step 2: \(msg)")
        }

        // 3. 16-question bilingual bank
        record("\n## 3. 16-Question Bilingual Interview Bank")
        record("| # | Lang | TTFT (ms) | Total (ms) | Length | Status | Notes |")
        record("|---|---|---:|---:|---:|---|---|")

        let questionBank: [(lang: String, text: String)] = [
            ("zh", "请你先做一个简短的自我介绍，重点讲讲你的核心优势。"),
            ("zh", "你做过最有挑战、最有成就感的一个项目是什么？你在里面主导了什么？"),
            ("zh", "你和同事或者产品经理在技术方案上产生过严重分歧吗？最后怎么解决的？"),
            ("zh", "为什么想来我们公司应聘这个岗位？"),
            ("zh", "你觉得自己目前在技术或工作习惯上最大的短板是什么？"),
            ("zh", "方便聊聊你目前的期望薪资和最快到岗时间吗？"),
            ("zh", "如果要设计一个支持每秒十万级写入的分布式限流系统，你会怎么设计？"),
            ("zh", "你们线上用 Kafka 扛高 QPS 流量时，遇到过消息积压和 rebalance 抖动吗？怎么处理的？"),
            ("en", "Tell me about yourself and the kind of backend systems you enjoy building."),
            ("en", "Describe a significant failure or outage you caused or dealt with, and what you learned."),
            ("en", "Give me an example of a time you showed technical leadership without formal authority."),
            ("en", "How would you design a globally distributed rate limiter with low tail latency?"),
            ("en", "Why are you looking to leave your current role right now?"),
            ("en", "Where do you see yourself growing technically over the next three to five years?"),
            ("en", "Tell me about a time you had to deliver a critical feature under extreme time pressure."),
            ("en", "Do you have any questions for me about the team or the role?")
        ]

        var recentHistory: [QAExchange] = []
        var ttftList: [Int] = []
        var totalList: [Int] = []

        for (index, item) in questionBank.enumerated() {
            let num = index + 1
            do {
                let ex = try await bridge.askQuestion(
                    item.text,
                    settings: settings,
                    recentHistory: Array(recentHistory.suffix(3)),
                    onDelta: nil
                )
                recentHistory.append(ex)
                let ttft = ex.firstTokenMs ?? ex.latencyMs ?? 0
                let total = ex.latencyMs ?? 0
                ttftList.append(ttft)
                totalList.append(total)

                let cjk = StressReportHelper.cjkCount(ex.answer)
                let latin = StressReportHelper.latinCount(ex.answer)
                let hasHeading = StressReportHelper.hasMarkdownHeading(ex.answer)

                var issueNotes: [String] = []
                if ex.answer.isEmpty {
                    issueNotes.append("empty answer")
                }
                if item.lang == "zh" {
                    if cjk <= latin { issueNotes.append("expected zh (cjk=\(cjk), latin=\(latin))") }
                    if ex.answer.count < 60 || ex.answer.count > 500 {
                        issueNotes.append("zh len=\(ex.answer.count) out of 60..500")
                    }
                } else {
                    if latin <= cjk { issueNotes.append("expected en (latin=\(latin), cjk=\(cjk))") }
                    let words = StressReportHelper.englishWordCount(ex.answer)
                    if words < 30 || words > 320 {
                        issueNotes.append("en words=\(words) out of 30..320")
                    }
                }
                if hasHeading {
                    issueNotes.append("contains # heading")
                }

                let lenStr = item.lang == "zh" ? "\(ex.answer.count) chars" : "\(StressReportHelper.englishWordCount(ex.answer)) words"
                if issueNotes.isEmpty {
                    record("| \(num) | \(item.lang) | \(ttft) | \(total) | \(lenStr) | PASS | OK |")
                } else {
                    let note = issueNotes.joined(separator: "; ")
                    record("| \(num) | \(item.lang) | \(ttft) | \(total) | \(lenStr) | FAIL | \(note) |")
                    hardFailures.append("Q\(num) (\(item.lang)): \(note)")
                }
            } catch {
                record("| \(num) | \(item.lang) | - | - | - | FAIL | \(error.localizedDescription) |")
                hardFailures.append("Q\(num) threw: \(error.localizedDescription)")
            }
        }

        // 4. Cancel mid-stream without killing warm daemon
        record("\n## 4. Cancel Mid-Stream Without Killing Warm Daemon")
        let spawnsBeforeCancel = bridge.agySpawnCount
        var cancelledTriggered = false
        let cancelTask = Task<Void, Never> { @MainActor in
            do {
                _ = try await bridge.askQuestion(
                    "请详细展开讲一下你们多级缓存一致性方案的每一个设计权衡和边界条件。",
                    settings: settings,
                    recentHistory: Array(recentHistory.suffix(3))
                ) { delta in
                    if !cancelledTriggered && !delta.isEmpty {
                        cancelledTriggered = true
                        bridge.cancelCurrentGeneration()
                    }
                }
            } catch {
                // Expected cancellation
            }
        }
        await cancelTask.value
        do {
            let afterCancel = try await bridge.askQuestion(
                "那缓存穿透你是怎么防的？",
                settings: settings,
                recentHistory: Array(recentHistory.suffix(3)),
                onDelta: nil
            )
            let spawnsAfterCancel = bridge.agySpawnCount
            if !afterCancel.answer.isEmpty && spawnsAfterCancel == spawnsBeforeCancel {
                record("- **PASS**: Next question succeeded after cancel with zero respawn (`agySpawnCount`=\(spawnsAfterCancel), latency=\(afterCancel.latencyMs ?? 0)ms)")
            } else {
                let msg = "Cancel check failed (spawns before=\(spawnsBeforeCancel), after=\(spawnsAfterCancel), empty=\(afterCancel.answer.isEmpty))"
                record("- **FAIL**: \(msg)")
                hardFailures.append("Step 4: \(msg)")
            }
        } catch {
            let msg = "Post-cancel question failed: \(error.localizedDescription)"
            record("- **FAIL**: \(msg)")
            hardFailures.append("Step 4: \(msg)")
        }

        // 5. SIGKILL daemon while idle, verify recovery
        record("\n## 5. Crash Recovery (`kill -9` While Idle)")
        if let pid = bridge.debugAgyProcessIdentifier {
            Darwin.kill(pid, SIGKILL)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let recoverStart = Date()
            do {
                let recovered = try await bridge.askQuestion(
                    "如果 Redis 主从切换期间出现短暂不可用，你的网关怎么兜底？",
                    settings: settings,
                    recentHistory: Array(recentHistory.suffix(3)),
                    onDelta: nil
                )
                let recoverMs = Int(Date().timeIntervalSince(recoverStart) * 1000)
                if !recovered.answer.isEmpty {
                    record("- **PASS**: Recovered from SIGKILL on PID \(pid) and answered in \(recoverMs)ms")
                } else {
                    record("- **FAIL**: Recovered answer was empty")
                    hardFailures.append("Step 5: empty answer after SIGKILL")
                }
            } catch {
                let msg = "Failed to recover after SIGKILL: \(error.localizedDescription)"
                record("- **FAIL**: \(msg)")
                hardFailures.append("Step 5: \(msg)")
            }
        } else {
            let msg = "No live agy PID found before SIGKILL test"
            record("- **FAIL**: \(msg)")
            hardFailures.append("Step 5: \(msg)")
        }

        // 6. Latency Summary
        let ttftP50 = StressReportHelper.percentile(ttftList, p: 0.50)
        let ttftP95 = StressReportHelper.percentile(ttftList, p: 0.95)
        let totalP50 = StressReportHelper.percentile(totalList, p: 0.50)
        let totalP95 = StressReportHelper.percentile(totalList, p: 0.95)

        if ttftP50 > 5_000 {
            warnings.append("TTFT p50 (\(ttftP50)ms) exceeded 5000ms threshold")
        }
        if ttftP95 > 10_000 {
            warnings.append("TTFT p95 (\(ttftP95)ms) exceeded 10000ms threshold")
        }

        record("\n## 6. Latency & Session Summary")
        record("| Metric | p50 | p95 |")
        record("|---|---:|---:|")
        record("| TTFT | \(ttftP50) ms | \(ttftP95) ms |")
        record("| Total | \(totalP50) ms | \(totalP95) ms |")
        record("\n- `debugAgyTurnCount` (current daemon): \(bridge.debugAgyTurnCount)")
        record("- Total `agySpawnCount`: \(bridge.agySpawnCount)")

        // 7. Ollama (qwen2.5:7b) Bilingual Speed Benchmark (non-fatal if Ollama unavailable)
        record("\n## 7. Ollama (`qwen2.5:7b`) Local Offline Speed Benchmark")
        var ollamaSettings = StressReportHelper.sampleSettings()
        ollamaSettings.backend = .ollama
        ollamaSettings.modelName = "qwen2.5:7b"
        let ollamaBridge = AgentBridge()
        await ollamaBridge.warmUp(with: ollamaSettings)
        if case .ready(let ollamaInfo) = ollamaBridge.state {
            record("- Ollama ready: `\(ollamaInfo)`")
            for (label, q) in [
                ("zh", "如果线上 Redis 集群突然出现热点 Key 把单分片 CPU 打满，你会怎么快速定位和止损？"),
                ("en", "Tell me about a time you resolved a severe production latency bottleneck.")
            ] {
                do {
                    let ex = try await ollamaBridge.askQuestion(q, settings: ollamaSettings, recentHistory: [], onDelta: nil)
                    let ttft = ex.firstTokenMs ?? ex.latencyMs ?? 0
                    let tot = ex.latencyMs ?? 0
                    let cjk = StressReportHelper.cjkCount(ex.answer)
                    let latin = StressReportHelper.latinCount(ex.answer)
                    let langOK = (label == "zh") ? (cjk > latin) : (latin > cjk)
                    record("- Ollama [\(label)]: TTFT=\(ttft)ms, Total=\(tot)ms, len=\(ex.answer.count), langMatch=\(langOK)")
                } catch {
                    record("- **WARN**: Ollama [\(label)] failed: \(error.localizedDescription)")
                    warnings.append("Ollama \(label) failed: \(error.localizedDescription)")
                }
            }
        } else {
            record("- **WARN**: Ollama not reachable (`\(ollamaBridge.state.statusText)`) — skipped")
            warnings.append("Ollama unavailable")
        }

        if !warnings.isEmpty {
            record("- **WARNINGS**: \(warnings.joined(separator: " | "))")
        }
        record("- **OVERALL**: \(hardFailures.isEmpty ? "PASS" : "FAIL (\(hardFailures.count) failure(s))")")

        StressReportHelper.writeAndPrint(lines.joined(separator: "\n"), name: "agent")
        return hardFailures.isEmpty
    }
}

// MARK: - Live Full-Pipeline Audio Stress Test (--stress-test-audio)

@MainActor
public enum AudioStressTestRunner {
    public static func run() async -> Bool {
        var lines: [String] = []
        var hardFailures: [String] = []
        var warnings: [String] = []

        func record(_ line: String) {
            lines.append(line)
            print(line)
            fflush(stdout)
        }

        record("# InterviewCue Full-Pipeline Audio Stress Test Report")
        record("- Timestamp: \(ISO8601DateFormatter().string(from: Date()))")

        let mutedStatus = runSimpleCommand("/usr/bin/osascript", args: ["-e", "output muted of (get volume settings)"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        record("- Output muted check: `\(mutedStatus.isEmpty ? "unknown" : mutedStatus)`")
        if mutedStatus.lowercased() == "true" {
            warnings.append("System output is muted; SCStream may receive silence from `say`")
        }

        let (zhVoice, enVoice) = pickSayVoices()
        record("- Selected TTS voices: zh=`\(zhVoice)`, en=`\(enVoice)`")

        let tempStoreDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InterviewCueAudioStress-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempStoreDir) }

        let realSettings = ContextStore().settings
        let tempStore = ContextStore(storageDirectory: tempStoreDir)
        tempStore.settings = realSettings
        tempStore.settings.backend = .agy
        tempStore.settings.audioSource = .systemAudio
        tempStore.settings.asrMode = .zhCN
        tempStore.settings.autoAnswerOnPause = true
        tempStore.settings.pauseThresholdSeconds = 1.4

        let bridge = AgentBridge()
        let audio = AudioTranscriptionService()
        let hotkeys = HotkeyManager()
        let vm = AppViewModel(
            contextStore: tempStore,
            agentBridge: bridge,
            audioService: audio,
            hotkeyManager: hotkeys
        )

        var detectedSegments: [String] = []
        let originalCallback = audio.onQuestionDetected
        audio.onQuestionDetected = { segment in
            detectedSegments.append(segment)
            record("  - `[onQuestionDetected]` \(segment)")
            originalCallback?(segment)
        }

        defer {
            audio.stopListening()
            bridge.stopSession()
        }

        record("\n## 0. Warm-Up & Audio Start")
        await bridge.warmUp(with: tempStore.settings)
        guard case .ready(let info) = bridge.state else {
            let msg = "Agent warm-up failed: \(bridge.state.statusText)"
            record("- **FAIL**: \(msg)")
            hardFailures.append(msg)
            StressReportHelper.writeAndPrint(lines.joined(separator: "\n"), name: "audio")
            return false
        }
        record("- Agent ready: `\(info)`")

        await audio.startListening(
            source: .systemAudio,
            asrMode: .zhCN,
            autoAnswerOnPause: true,
            pauseThresholdSeconds: 1.4
        )
        if !audio.isListening {
            let msg = "Audio startListening failed (likely macOS TCC permission needed): status=\(audio.permissionStatusText), error=\(audio.errorMessage ?? "none")"
            record("- **FAIL (PERMISSION/AUDIO)**: \(msg)")
            hardFailures.append(msg)
            StressReportHelper.writeAndPrint(lines.joined(separator: "\n"), name: "audio")
            return false
        }
        record("- Listening active: `\(audio.permissionStatusText)`")
        try? await Task.sleep(nanoseconds: 1_000_000_000)

        // Scenario 1: Standard Chinese question
        record("\n## Scenario 1: Chinese Question")
        let countBefore1 = vm.feed.count
        await speak(voice: zhVoice, text: "请你简单介绍一下你在分布式缓存性能优化方面最有代表性的项目经历。")
        let s1OK = await waitUntil(timeout: 40.0) {
            vm.feed.count == countBefore1 + 1 && vm.feed.last?.status == .done
        }
        if s1OK, let card = vm.feed.last {
            record("- **PASS**: 1 card done. Q=`\(card.question)` | Answer chars=\(card.answer.count)")
        } else {
            let msg = "Expected 1 done card; feedCount=\(vm.feed.count) (was \(countBefore1)), lastStatus=\(String(describing: vm.feed.last?.status)), live=`\(audio.liveTranscript)`"
            record("- **FAIL**: \(msg)")
            hardFailures.append("Scenario 1: \(msg)")
        }

        // Scenario 2: English question under zh-CN ASR (WARN only)
        record("\n## Scenario 2: English Question Under zh-CN ASR (Observational / WARN only)")
        let countBefore2 = vm.feed.count
        await speak(voice: enVoice, text: "Tell me about a time you resolved a difficult production outage.")
        let s2Done = await waitUntil(timeout: 35.0) {
            vm.feed.count > countBefore2 && vm.feed.last?.status == .done
        }
        if s2Done, let card = vm.feed.last {
            record("- **INFO/PASS**: Transcribed Q=`\(card.question)` | Answer chars=\(card.answer.count)")
        } else {
            let msg = "English under zh-CN did not complete cleanly (live=`\(audio.liveTranscript)`)"
            record("- **WARN**: \(msg)")
            warnings.append("Scenario 2: \(msg)")
        }
        audio.clearTranscript()
        try? await Task.sleep(nanoseconds: 1_500_000_000)

        // Scenario 3: Interjection while streaming
        record("\n## Scenario 3: Interjection While Streaming")
        let countBefore3 = vm.feed.count
        await speak(voice: zhVoice, text: "你在高并发网关架构设计中，是如何保证核心接口低延迟和高可用的？")
        let startedStreaming = await waitUntil(timeout: 20.0) {
            vm.feed.count > countBefore3 && (vm.feed.last?.status == .streaming || vm.feed.last?.status == .done)
        }
        let firstCardID = vm.feed.dropFirst(countBefore3).first?.id
        if startedStreaming {
            // Wait briefly for first text chunk (or immediately play interjection if already streaming)
            _ = await waitUntil(timeout: 8.0) {
                guard let id = firstCardID, let card = vm.feed.first(where: { $0.id == id }) else { return false }
                return !card.answer.isEmpty
            }
            await speak(voice: zhVoice, text: "对，补充一下，主要想听你在性能优化方面的具体经验。")
        }
        let s3Done = await waitUntil(timeout: 55.0) {
            vm.feed.count >= countBefore3 + 2
                && vm.feed.dropFirst(countBefore3).allSatisfy { $0.status == .done && !$0.answer.isEmpty }
        }
        if s3Done, let firstID = firstCardID, let firstCard = vm.feed.first(where: { $0.id == firstID }) {
            record("- **PASS**: First card preserved intact (`\(firstCard.answer.count)` chars, status=done) and interjection queued & completed. New cards=\(vm.feed.count - countBefore3)")
        } else {
            let summary = vm.feed.dropFirst(countBefore3).map { "[\($0.status)] Q=\($0.question) (ans=\($0.answer.count))" }.joined(separator: " ; ")
            let msg = "Interjection scenario did not produce 2 completed cards: \(summary)"
            record("- **FAIL**: \(msg)")
            hardFailures.append("Scenario 3: \(msg)")
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)

        // Scenario 4: Split question (1.6s pause)
        record("\n## Scenario 4: Split Question With 1.6s Pause")
        let countBefore4 = vm.feed.count
        await speak(voice: zhVoice, text: "你能讲讲在过去几年里")
        try? await Task.sleep(nanoseconds: 1_600_000_000)
        await speak(voice: zhVoice, text: "你最有挑战的一个项目吗？")
        _ = await waitUntil(timeout: 45.0) {
            vm.feed.count > countBefore4 && vm.feed.dropFirst(countBefore4).allSatisfy { $0.status == .done }
        }
        let added4 = vm.feed.count - countBefore4
        if added4 == 1, let card = vm.feed.last {
            record("- **PASS**: Merged into 1 card: Q=`\(card.question)`")
        } else if added4 >= 2 {
            let qs = vm.feed.dropFirst(countBefore4).map { $0.question }.joined(separator: " | ")
            record("- **WARN**: Split into \(added4) cards: \(qs)")
            warnings.append("Scenario 4 split into \(added4) cards")
        } else {
            let msg = "No card created for split question"
            record("- **FAIL**: \(msg)")
            hardFailures.append("Scenario 4: \(msg)")
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)

        // Scenario 5: Short filler ignored
        record("\n## Scenario 5: Short Filler Ignored")
        let countBefore5 = vm.feed.count
        await speak(voice: zhVoice, text: "嗯，好的。")
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        if vm.feed.count == countBefore5 {
            record("- **PASS**: Filler did not create any new card.")
        } else {
            let extra = vm.feed.dropFirst(countBefore5).map { $0.question }.joined(separator: " | ")
            let msg = "Filler triggered a card: \(extra)"
            record("- **FAIL**: \(msg)")
            hardFailures.append("Scenario 5: \(msg)")
        }

        // Scenario 6: Long ~60s monologue across rollover
        record("\n## Scenario 6: Long Monologue Across Rollover (~60s)")
        let countBefore6 = vm.feed.count
        let longText = """
        我们团队最近正在重构核心交易链路，背景是去年的双十一大促期间，上游订单网关在高峰时段出现了比较明显的长尾延迟抖动，导致部分用户的支付确认页面响应变慢。
        当时排查下来发现既有热点商品缓存击穿的问题，也有下游风控服务在突发流量下的线程池排队问题，同时跨机房数据库同步在网络抖动时也放大了重试风暴。
        今年我们计划在网关层引入自适应熔断、多级本地缓存和异步削峰队列，同时希望在架构上能做到平滑灰度发布和自动化压测回归。
        结合你过去在大规模高并发分布式系统里的实战经验，如果你来主导这个重构项目，你会怎么分阶段推进以及如何评估关键风险？
        """
        await speak(voice: zhVoice, text: longText, rate: 170)
        let s6Done = await waitUntil(timeout: 50.0) {
            vm.feed.count > countBefore6 && vm.feed.dropFirst(countBefore6).allSatisfy { $0.status == .done }
        }
        let added6 = vm.feed.count - countBefore6
        if s6Done && added6 == 1, let card = vm.feed.last {
            let hasStart = card.question.contains("重构") || card.question.contains("交易") || card.question.contains("大促")
            let hasEnd = card.question.contains("风险") || card.question.contains("推进") || card.question.contains("评估")
            if hasStart && hasEnd {
                record("- **PASS**: 1 card captured across rollover (start & end preserved). Q=`\(card.question)`")
            } else {
                let msg = "1 card captured but boundary words missing (hasStart=\(hasStart), hasEnd=\(hasEnd)): Q=`\(card.question)`"
                record("- **WARN**: \(msg)")
                warnings.append("Scenario 6: \(msg)")
            }
        } else {
            let qs = vm.feed.dropFirst(countBefore6).map { $0.question }.joined(separator: " || ")
            let msg = "Expected 1 completed card across rollover, got \(added6): \(qs)"
            record("- **FAIL**: \(msg)")
            hardFailures.append("Scenario 6: \(msg)")
        }

        record("\n## Summary")
        record("- Total `onQuestionDetected` events: \(detectedSegments.count)")
        record("- Warnings: \(warnings.isEmpty ? "none" : warnings.joined(separator: " | "))")
        record("- **OVERALL**: \(hardFailures.isEmpty ? "PASS" : "FAIL (\(hardFailures.count) failure(s))")")

        StressReportHelper.writeAndPrint(lines.joined(separator: "\n"), name: "audio")
        return hardFailures.isEmpty
    }

    private static func pickSayVoices() -> (zh: String, en: String) {
        let output = runSimpleCommand("/usr/bin/say", args: ["-v", "?"])
        var zhVoice = "Tingting"
        var enVoice = "Samantha"
        var foundZh = false
        var foundEn = false
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if !foundZh && trimmed.contains("zh_CN") {
                if let name = trimmed.components(separatedBy: "  ").first?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
                    zhVoice = name
                    foundZh = true
                }
            }
            if !foundEn && trimmed.contains("en_US") {
                if let name = trimmed.components(separatedBy: "  ").first?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
                    if name == "Samantha" {
                        enVoice = name
                        foundEn = true
                    } else if enVoice == "Samantha" {
                        enVoice = name
                    }
                }
            }
        }
        return (zhVoice, enVoice)
    }

    private static func speak(voice: String, text: String, rate: Int? = nil) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/say")
                var args = ["-v", voice]
                if let rate {
                    args.append(contentsOf: ["-r", "\(rate)"])
                }
                args.append(text)
                proc.arguments = args
                proc.terminationHandler = { _ in
                    continuation.resume()
                }
                do {
                    try proc.run()
                } catch {
                    continuation.resume()
                }
            }
        }
    }

    private static func runSimpleCommand(_ path: String, args: [String]) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }

    private static func waitUntil(timeout: TimeInterval, condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return condition()
    }
}
