import AppKit
import Darwin
import Foundation

@main
enum InterviewCueLauncher {
    static func main() async {
        let args = CommandLine.arguments
        if args.contains("--smoke-test-agy") {
            let passed = await SmokeTestRunner.runAgySmokeTest()
            Foundation.exit(passed ? 0 : 1)
        }
        if args.contains("--stress-test-agent") {
            let passed = await AgentStressTestRunner.run()
            Foundation.exit(passed ? 0 : 1)
        }
        if args.contains("--probe-models") {
            await ModelProbeRunner.run()
            Foundation.exit(0)
        }

        launchGUI()
    }

    private static func launchGUI() {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let delegate = AppDelegate()
            app.delegate = delegate
            withExtendedLifetime(delegate) {
                app.run()
            }
        }
    }
}

/// Automated headless end-to-end smoke test verifying persistent warm `agy` bilingual interview Q&A.
@MainActor
enum SmokeTestRunner {
    static func runAgySmokeTest() async -> Bool {
        log("=== InterviewCue Smoke Test (--smoke-test-agy) ===")

        let bridge = AgentBridge()
        bridge.refreshDetectedCLIs()
        log("Detected agy path: \(bridge.detectedCLIs[.agy] ?? "not found on PATH (will inspect default locations)")")

        var settings = InterviewSettings()
        settings.companyName = "字节跳动 / ByteDance"
        settings.roleTitle = "Senior Backend Infrastructure Engineer (高级后端架构师)"
        settings.interviewRoundNotes = "技术二面 · 中英双语考察"
        settings.jobDescription = """
        Build ultra-low-latency distributed caching, streaming RPC services, and multi-region failover systems.
        Focus on p99 tail latency optimization, hot-key mitigation, and cross-team technical leadership.
        """
        settings.candidateSummary = """
        我叫林默，有6年高并发后端与分布式系统经验。最近在一家头部互联网公司负责核心推荐引擎网关和分布式缓存架构，
        主导了多级缓存与热点 Key 动态分片改造，把核心接口 P99 延迟从 125ms 降到了 18ms，系统可用性提升到 99.99%。
        """
        settings.backend = .agy
        settings.modelName = AgentBackendKind.agy.defaultModel

        defer {
            bridge.stopSession()
        }

        // 1. Warm up persistent agy daemon
        let warmStart = Date()
        await bridge.warmUp(with: settings)
        let warmMs = Int(Date().timeIntervalSince(warmStart) * 1000.0)

        guard case .ready(let backendInfo) = bridge.state else {
            log("FAIL: Warm-up did not reach .ready state. Current state: \(bridge.state.statusText)")
            return false
        }
        log("PASS [Warm-up]: state=\(backendInfo), elapsed=\(warmMs)ms")

        // 2. Ask English question
        let enQuestion = "Tell me about a time you resolved a severe production latency bottleneck and what trade-offs you had to make."
        do {
            let start = Date()
            let enExchange = try await bridge.askQuestion(
                enQuestion,
                settings: settings,
                recentHistory: [],
                onDelta: nil
            )
            let elapsedMs = enExchange.latencyMs ?? Int(Date().timeIntervalSince(start) * 1000.0)
            let answer = enExchange.answer.trimmingCharacters(in: .whitespacesAndNewlines)

            log("\n--- [EN Question] ---")
            log("Q: \(enQuestion)")
            log("Backend: \(enExchange.backendUsed) | Latency: \(elapsedMs)ms | Chars: \(answer.count)")
            log("A:\n\(answer)")

            guard !answer.isEmpty, containsLatinLetters(answer), !isPrimarilyCJK(answer) else {
                log("FAIL: English question did not produce a non-empty spoken English answer.")
                return false
            }

            // 3. Ask Chinese question on the same warm session
            let zhQuestion = "如果线上 Redis 集群突然出现热点 Key 把单分片 CPU 打满，你会怎么快速定位和止损？"
            let zhStart = Date()
            let zhExchange = try await bridge.askQuestion(
                zhQuestion,
                settings: settings,
                recentHistory: [enExchange],
                onDelta: nil
            )
            let zhElapsedMs = zhExchange.latencyMs ?? Int(Date().timeIntervalSince(zhStart) * 1000.0)
            let zhAnswer = zhExchange.answer.trimmingCharacters(in: .whitespacesAndNewlines)

            log("\n--- [ZH Question] ---")
            log("Q: \(zhQuestion)")
            log("Backend: \(zhExchange.backendUsed) | Latency: \(zhElapsedMs)ms | Chars: \(zhAnswer.count)")
            log("A:\n\(zhAnswer)")

            guard !zhAnswer.isEmpty, containsCJK(zhAnswer) else {
                log("FAIL: Chinese question did not produce a non-empty spoken Chinese answer.")
                return false
            }

            log("\n=== Smoke Test Summary ===")
            log("Warm-up: \(warmMs)ms | EN turn: \(elapsedMs)ms | ZH turn: \(zhElapsedMs)ms")
            log("RESULT: ALL CHECKS PASSED")
            return true
        } catch {
            log("FAIL: Smoke test threw error: \(error.localizedDescription)")
            return false
        }
    }

    private static func log(_ message: String) {
        print(message)
        fflush(stdout)
    }

    private static func containsLatinLetters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122)
        }
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
        }
    }

    private static func isPrimarilyCJK(_ text: String) -> Bool {
        let cjkCount = text.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
        let latinCount = text.unicodeScalars.filter {
            ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122)
        }.count
        return cjkCount > latinCount
    }
}

@MainActor
enum ModelProbeRunner {
    static func run() async {
        print("=== InterviewCue Live Model Detection Probe (--probe-models) ===")
        let bridge = AgentBridge()
        bridge.refreshDetectedCLIs()

        for backend in AgentBackendKind.allCases {
            let bin = bridge.detectedCLIs[backend] ?? "not found"
            let models = await bridge.refreshModels(for: backend, customBinaryPath: "", force: true)
            let state = bridge.modelDiscoveryState[backend] ?? .idle
            print("\n[\(backend.rawValue)] binary=\(bin)")
            print("  state=\(state)")
            print("  models (\(models.count)): \(models.map(\.pillLabel).joined(separator: ", "))")
        }
        fflush(stdout)
    }
}
