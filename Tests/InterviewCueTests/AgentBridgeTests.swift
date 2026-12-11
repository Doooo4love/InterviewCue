import Foundation
import AppKit
import CoreGraphics
import Testing
@testable import InterviewCue

@Suite("InterviewCue Core & AgentBridge Tests")
struct AgentBridgeTests {

    // MARK: - agy NDJSON Stream Parsing

    @Test("Parse agy init event")
    func agyStreamParsesInitEvent() {
        let line = #"{"event":"init","conversation_id":"conv-abc-123","init":{"model":"gemini-4-hydrogen-low","cwd":"/tmp"}}"#
        let event = AgyStreamParser.parseLine(line)
        #expect(event == .initialized(conversationID: "conv-abc-123", model: "gemini-4-hydrogen-low"))
    }

    @Test("Parse agy ACTIVE and DONE text deltas")
    func agyStreamParsesActiveAndDoneTextDeltas() {
        let activeLine = #"{"event":"step_update","step_update":{"conversation_id":"conv-1","step_index":3,"state":"ACTIVE","step_type":"agent_response","text_delta":"In my last role, "}}"#
        let doneLine = #"{"event":"step_update","step_update":{"conversation_id":"conv-1","step_index":3,"state":"DONE","step_type":"agent_response","text_delta":"I built a streaming pipeline."}}"#
        let nonAgentLine = #"{"event":"step_update","step_update":{"conversation_id":"conv-1","step_index":1,"state":"DONE","step_type":"system_message"}}"#

        #expect(
            AgyStreamParser.parseLine(activeLine)
            == .stepDelta(stepIndex: 3, state: "ACTIVE", stepType: "agent_response", textDelta: "In my last role, ")
        )
        #expect(
            AgyStreamParser.parseLine(doneLine)
            == .stepDelta(stepIndex: 3, state: "DONE", stepType: "agent_response", textDelta: "I built a streaming pipeline.")
        )
        #expect(AgyStreamParser.parseLine(nonAgentLine) == .ignored)
    }

    @Test("Parse agy result success and error events")
    func agyStreamParsesResultSuccessAndErrorStatus() {
        let successLine = #"{"event":"result","result":{"conversation_id":"conv-1","status":"SUCCESS","response":"Final spoken response","duration_seconds":1.2}}"#
        #expect(
            AgyStreamParser.parseLine(successLine)
            == .result(conversationID: "conv-1", status: "SUCCESS", response: "Final spoken response", errorMessage: nil)
        )

        let errorResultLine = #"{"event":"result","result":{"conversation_id":"conv-1","status":"ERROR","response":"","error":"Rate limit exceeded"}}"#
        #expect(
            AgyStreamParser.parseLine(errorResultLine)
            == .result(conversationID: "conv-1", status: "ERROR", response: "", errorMessage: "Rate limit exceeded")
        )

        let topLevelErrorLine = #"{"event":"error","conversation_id":"conv-2","error":"Authentication required"}"#
        #expect(
            AgyStreamParser.parseLine(topLevelErrorLine)
            == .result(conversationID: "conv-2", status: "ERROR", response: "", errorMessage: "Authentication required")
        )

        #expect(AgyStreamParser.parseLine("   \n") == .ignored)
        #expect(AgyStreamParser.parseLine("not valid json") == .ignored)
    }

    @Test("Parse Claude and Codex stream events")
    func claudeAndCodexStreamParsers() {
        let claudeInit = #"{"type":"system","subtype":"init","session_id":"sess-42"}"#
        let claudeDelta = #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hello"}}}"#
        let claudeResultErr = #"{"type":"result","session_id":"sess-42","is_error":true,"result":"403 invalid api-key"}"#

        #expect(ClaudeStreamParser.parseLine(claudeInit) == .initialized(sessionID: "sess-42"))
        #expect(ClaudeStreamParser.parseLine(claudeDelta) == .textDelta("Hello"))
        #expect(ClaudeStreamParser.parseLine(claudeResultErr) == .result(sessionID: "sess-42", isError: true, text: "403 invalid api-key"))

        let codexDelta = #"{"type":"item.delta","delta":"Chunk "}"#
        let codexDone = #"{"type":"item.completed","item":{"type":"agent_message","text":"Full message"}}"#
        let codexFail = #"{"type":"turn.failed","error":{"message":"Quota exceeded"}}"#

        #expect(CodexStreamParser.parseLine(codexDelta) == .delta("Chunk "))
        #expect(CodexStreamParser.parseLine(codexDone) == .completedMessage("Full message"))
        #expect(CodexStreamParser.parseLine(codexFail) == .error("Quota exceeded"))
    }

    // MARK: - ContextStore Persistence, Import, and Directory Scan

    @MainActor
    @Test("ContextStore save and reload round-trip")
    func contextStoreSaveAndReload() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InterviewCueTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ContextStore(storageDirectory: tempDir)
        store.settings = InterviewSettings(
            companyName: "Anthropic",
            roleTitle: "Staff macOS Engineer",
            jobDescription: "Build low-latency Swift desktop tooling.",
            interviewRoundNotes: "Hiring Manager Behavioral + Architecture",
            candidateSummary: "8 years macOS/SwiftUI/Audio DSP experience.",
            importedFilesSummary: "Resume digest",
            backgroundDirectoryPath: "/tmp/dossier",
            backend: .agy,
            modelName: "gemini-4-hydrogen-low",
            customBinaryPath: "",
            audioSource: .both,
            asrMode: .enUS,
            autoAnswerOnPause: false,
            pauseThresholdSeconds: 2.0,
            overlayOpacity: 0.88,
            answerFontSize: 19.0
        )

        let exchange = QAExchange(
            question: "Tell me about a concurrency bug you solved.",
            answer: "In my previous team, we isolated pipe reads off the main actor.",
            latencyMs: 920,
            backendUsed: "agy · gemini-4-hydrogen-low"
        )
        store.appendExchange(exchange)
        store.save()

        let reloaded = ContextStore(storageDirectory: tempDir)
        #expect(reloaded.settings == store.settings)
        #expect(reloaded.history.count == 1)
        #expect(reloaded.history.first?.question == exchange.question)
        #expect(reloaded.history.first?.answer == exchange.answer)
        #expect(reloaded.history.first?.latencyMs == 920)

        reloaded.clearImportedFiles()
        #expect(reloaded.settings.importedFilesSummary == "")
        #expect(reloaded.settings.backgroundDirectoryPath == "")

        reloaded.clearHistory()
        #expect(reloaded.history.isEmpty)
    }

    @MainActor
    @Test("ContextStore importDocument supports Markdown and PDF")
    func contextStoreImportDocumentTextAndPDF() throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InterviewCueImport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let storageDir = rootDir.appendingPathComponent("storage", isDirectory: true)
        let store = ContextStore(storageDirectory: storageDir)

        let mdURL = rootDir.appendingPathComponent("projects.md")
        try "Built InterviewCue with ScreenCaptureKit and agy daemon.".write(to: mdURL, atomically: true, encoding: .utf8)
        let importedMD = try store.importDocument(from: mdURL)
        #expect(importedMD.contains("projects.md"))
        #expect(store.settings.importedFilesSummary.contains("ScreenCaptureKit"))

        let pdfURL = rootDir.appendingPathComponent("resume.pdf")
        try createTestPDF(at: pdfURL, text: "Led macOS Swift audio pipeline with sub-second response.")
        let importedPDF = try store.importDocument(from: pdfURL)
        #expect(importedPDF.contains("resume.pdf"))
        #expect(store.settings.importedFilesSummary.contains("macOS Swift audio pipeline"))

        let reloaded = ContextStore(storageDirectory: storageDir)
        #expect(reloaded.settings.importedFilesSummary.contains("projects.md"))
        #expect(reloaded.settings.importedFilesSummary.contains("resume.pdf"))
    }

    @MainActor
    @Test("ContextStore scanBackgroundDirectory skips hidden/.git/node_modules and caps digest")
    func contextStoreScanBackgroundDirectory() throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InterviewCueScan-\(UUID().uuidString)", isDirectory: true)
        let storageDir = rootDir.appendingPathComponent("_store", isDirectory: true)
        let dossierDir = rootDir.appendingPathComponent("dossier", isDirectory: true)
        let gitDir = dossierDir.appendingPathComponent(".git", isDirectory: true)
        let nodeModulesDir = dossierDir.appendingPathComponent("node_modules", isDirectory: true)
        let subDir = dossierDir.appendingPathComponent("notes", isDirectory: true)

        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nodeModulesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        try "SKIP_GIT_SECRET".write(to: gitDir.appendingPathComponent("config.md"), atomically: true, encoding: .utf8)
        try "SKIP_NODE_MODULE".write(to: nodeModulesDir.appendingPathComponent("pkg.json"), atomically: true, encoding: .utf8)
        try "SKIP_HIDDEN_FILE".write(to: dossierDir.appendingPathComponent(".secret.txt"), atomically: true, encoding: .utf8)
        try "Core architecture experience with Swift actors.".write(to: dossierDir.appendingPathComponent("01_resume.md"), atomically: true, encoding: .utf8)
        try String(repeating: "A", count: 30_000).write(to: subDir.appendingPathComponent("02_long.txt"), atomically: true, encoding: .utf8)

        let store = ContextStore(storageDirectory: storageDir)
        let digest = try store.scanBackgroundDirectory(dossierDir)

        #expect(store.settings.backgroundDirectoryPath == dossierDir.path)
        #expect(digest.contains("01_resume.md"))
        #expect(digest.contains("Core architecture experience"))
        #expect(!digest.contains("SKIP_GIT_SECRET"))
        #expect(!digest.contains("SKIP_NODE_MODULE"))
        #expect(!digest.contains("SKIP_HIDDEN_FILE"))
        #expect(digest.count <= 25_000)
    }

    // MARK: - Prompt Engineering Tests

    @Test("Prompt construction enforces language mirroring, zero-tool rules, and context injection")
    func promptConstructionRules() {
        let settings = InterviewSettings(
            companyName: "Stripe",
            roleTitle: "Senior Systems Engineer",
            jobDescription: "High-throughput payment reliability and low-latency APIs.",
            interviewRoundNotes: "System Design + Past Experience",
            candidateSummary: "Built distributed ledger reconciliation reducing p99 latency by 45%.",
            importedFilesSummary: "=== resume.md ===\nLed Go/Swift migration."
        )

        let warmUp = InterviewPromptBuilder.buildWarmUpPrompt(settings: settings)
        #expect(warmUp.contains("Stripe"))
        #expect(warmUp.contains("Senior Systems Engineer"))
        #expect(warmUp.contains("High-throughput payment reliability"))
        #expect(warmUp.contains("reducing p99 latency by 45%"))
        #expect(warmUp.contains("Led Go/Swift migration"))
        #expect(warmUp.contains("STRICT LANGUAGE MIRRORING"))
        #expect(warmUp.contains("DO NOT call any tools"))
        #expect(warmUp.contains("READY"))

        let englishPrompt = InterviewPromptBuilder.buildQuestionPrompt(
            question: "Walk me through how you handled a production outage.",
            settings: settings,
            recentHistory: [],
            includeFullContext: false
        )
        #expect(englishPrompt.contains("[LIVE_INTERVIEW_QUESTION]"))
        #expect(englishPrompt.contains("Do NOT call any tools"))
        #expect(englishPrompt.contains("spoken English"))

        let chinesePrompt = InterviewPromptBuilder.buildQuestionPrompt(
            question: "你之前做过的项目里，怎么解决高并发下的延迟抖动问题？",
            settings: settings,
            recentHistory: [],
            includeFullContext: true
        )
        #expect(chinesePrompt.contains("[LIVE_INTERVIEW_QUESTION]"))
        #expect(chinesePrompt.contains("spoken Chinese"))
        #expect(chinesePrompt.contains("Stripe"))
        #expect(chinesePrompt.contains("NO `#` headers"))

        let lastExchange = QAExchange(
            question: "介绍一下你最有成就感的项目。",
            answer: "我之前主导了分布式对账系统的重构，把 p99 延迟降低了 45%。",
            backendUsed: "agy · gemini-4-hydrogen-low"
        )
        let flipPrompt = InterviewPromptBuilder.buildFollowUpPrompt(
            kind: .flipLanguage,
            lastExchange: lastExchange,
            settings: settings,
            includeFullContext: false
        )
        #expect(flipPrompt.contains("[LIVE_INTERVIEW_FOLLOWUP]"))
        #expect(flipPrompt.contains("Switch from Chinese to natural colloquial spoken English"))
        #expect(flipPrompt.contains("Do NOT call any tools"))
    }

    // MARK: - CLI Resolution & PATH Augmentation

    @Test("Augmented PATH and custom binary resolution")
    func augmentedEnvironmentAndCustomBinaryResolution() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InterviewCueCLI-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fakeAgy = tempDir.appendingPathComponent("agy")
        try "#!/bin/sh\nexit 0\n".write(to: fakeAgy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeAgy.path)

        #expect(AgentBridge.resolveBinaryPath(for: .agy, customPath: fakeAgy.path) == fakeAgy.path)
        #expect(AgentBridge.resolveBinaryPath(for: .agy, customPath: tempDir.path) == fakeAgy.path)

        let env = AgentBridge.augmentedEnvironment(customBinaryPath: fakeAgy.path)
        let pathValue = env["PATH"] ?? ""
        #expect(pathValue.contains(tempDir.path))
        #expect(pathValue.contains("/opt/homebrew/bin"))
        #expect(pathValue.contains("/usr/local/bin"))
        #expect(pathValue.contains(".local/bin"))
    }

    @Test("InterviewSettings defaults excludeFromScreenCapture to true and round-trips")
    func interviewSettingsExcludeFromScreenCapture() throws {
        let legacyJSON = #"{"companyName":"TestCo","roleTitle":"iOS Engineer"}"#
        let legacyData = try #require(legacyJSON.data(using: .utf8))
        let decodedLegacy = try JSONDecoder().decode(InterviewSettings.self, from: legacyData)
        #expect(decodedLegacy.companyName == "TestCo")
        #expect(decodedLegacy.excludeFromScreenCapture == true)

        var custom = InterviewSettings()
        custom.excludeFromScreenCapture = false
        let encoded = try JSONEncoder().encode(custom)
        let roundTripped = try JSONDecoder().decode(InterviewSettings.self, from: encoded)
        #expect(roundTripped.excludeFromScreenCapture == false)
    }

    // MARK: - Bilingual UI & Live Model Discovery Parsers

    @Test("UILanguage round-trips in InterviewSettings and AppLocalization switches cleanly")
    func uiLanguageRoundTripAndLocalization() throws {
        let legacyJSON = #"{"companyName":"TestCo"}"#
        let decodedLegacy = try JSONDecoder().decode(InterviewSettings.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.uiLanguage == .system)

        var custom = InterviewSettings()
        custom.uiLanguage = .en
        let encoded = try JSONEncoder().encode(custom)
        let roundTripped = try JSONDecoder().decode(InterviewSettings.self, from: encoded)
        #expect(roundTripped.uiLanguage == .en)

        let previous = AppLocalization.current
        defer { AppLocalization.set(previous == .zhHans ? .zhHans : .en) }

        AppLocalization.set(.zhHans)
        #expect(AppLocalization.t("开始监听", "Listen") == "开始监听")
        #expect(QuickFollowUpKind.concise30s.displayName == "精简到30秒")

        AppLocalization.set(.en)
        #expect(AppLocalization.t("开始监听", "Listen") == "Listen")
        #expect(QuickFollowUpKind.concise30s.displayName == "Shorten (30s)")
    }

    @Test("Parse Claude Code initialize response, settings.json, and --help aliases")
    func parseClaudeModelDiscoverySources() throws {
        let initLine = """
        {"type":"control_response","response":{"subtype":"success","request_id":"ic_init","response":{"models":[{"value":"default","resolvedModel":"qwen3.7-plus[1m]","displayName":"Default (recommended)","description":"Use default"},{"value":"opus","resolvedModel":"qwen3.7-plus","displayName":"qwen3.7-plus","description":"Custom Opus"},{"value":"fable","resolvedModel":"qwen3.7-plus","displayName":"qwen3.7-plus","description":"Custom Fable"},{"value":"haiku","resolvedModel":"claude-haiku-4-5","displayName":"Haiku","description":"Fast model"}]}}}
        """
        let liveModels = AgentBridge.parseClaudeInitializeModels(initLine)
        #expect(liveModels.map(\.id) == ["default", "opus", "fable", "haiku"])
        #expect(liveModels[0].pillLabel == "default (qwen3.7-plus[1m])")
        #expect(liveModels[3].pillLabel == "haiku (claude-haiku-4-5)")

        let settingsJSON = """
        {"availableModels":["claude-sonnet-4-6","claude-haiku-4-5"],"model":"sonnet","env":{"ANTHROPIC_DEFAULT_HAIKU_MODEL":"qwen3.7-plus"}}
        """
        let settingsModels = AgentBridge.parseClaudeSettingsModels(data: Data(settingsJSON.utf8))
        #expect(settingsModels.map(\.id) == ["claude-sonnet-4-6", "claude-haiku-4-5", "sonnet", "qwen3.7-plus"])

        let helpText = """
          --model <model>                       Model for the current session. Provide
                                                an alias for the latest model (e.g.
                                                'fable', 'opus', or 'sonnet') or a
                                                model's full name (e.g. 'claude-fable-5').
        """
        let helpAliases = AgentBridge.parseClaudeHelpAliases(helpText)
        #expect(helpAliases.map(\.id) == ["fable", "opus", "sonnet", "claude-fable-5"])
    }

    @Test("Parse Codex models_cache.json, config.toml, and app-server model/list")
    func parseCodexModelDiscoverySources() {
        let cacheJSON = """
        {"models":[
          {"slug":"gpt-6.1-sol","display_name":"GPT-6.1-Sol","visibility":"list","supported_in_api":true,"priority":5},
          {"slug":"gpt-reserve","display_name":"GPT-Reserve","visibility":"hide","supported_in_api":true,"priority":1},
          {"slug":"gpt-6.2-sol","display_name":"GPT-6.2-Sol","visibility":"list","supported_in_api":true,"priority":2},
          {"slug":"gpt-disabled","display_name":"Disabled","visibility":"list","supported_in_api":false,"priority":3}
        ]}
        """
        let cached = AgentBridge.parseCodexModelsCache(data: Data(cacheJSON.utf8))
        #expect(cached.map(\.id) == ["gpt-6.2-sol", "gpt-6.1-sol"])
        // Case-insensitive match avoids redundant "gpt-6.2-sol (GPT-6.2-Sol)"
        #expect(cached[0].pillLabel == "gpt-6.2-sol")

        let configTOML = """
        # Codex configuration
        model_reasoning_effort = "xhigh"
        model_provider = "openai"
        model = "gpt-6.2-sol"

        [profiles.fast]
        model = "gpt-6-luna" # inline comment
        """
        let configured = AgentBridge.parseCodexConfigModels(configTOML)
        #expect(configured == ["gpt-6.2-sol", "gpt-6-luna"])

        let rpcLine = """
        {"jsonrpc":"2.0","id":2,"result":{"data":[{"id":"gpt-6.2-astra","displayName":"GPT-6.2-Astra","hidden":false},{"id":"internal-hidden","hidden":true}]}}
        """
        let rpcModels = AgentBridge.parseCodexAppServerModels(rpcLine)
        #expect(rpcModels.map(\.id) == ["gpt-6.2-astra"])
    }

    @Test("Parse Ollama /api/tags and ollama list filtering out embedding models")
    func parseOllamaModelDiscoverySources() {
        let tagsJSON = """
        {"models":[
          {"name":"qwen2.5:7b","details":{"parameter_size":"7.6B"},"capabilities":["completion","tools"]},
          {"name":"nomic-embed-text:latest","details":{"parameter_size":"137M"},"capabilities":["embedding"]}
        ]}
        """
        let fromTags = AgentBridge.parseOllamaTagsModels(data: Data(tagsJSON.utf8))
        #expect(fromTags.map(\.id) == ["qwen2.5:7b"])
        #expect(fromTags[0].detail == "7.6B")

        let listOut = """
        NAME                       ID              SIZE      MODIFIED
        qwen2.5:7b                 845dbda0ea48    4.7 GB    3 months ago
        nomic-embed-text:latest    0a109f422b47    274 MB    3 months ago
        """
        let fromList = AgentBridge.parseOllamaListOutput(listOut)
        #expect(fromList.map(\.id) == ["qwen2.5:7b"])
    }

    @Test("chooseModel resolves stale models across Claude, Codex, and Ollama")
    func chooseModelAcrossBackends() {
        let claudeModels = [DiscoveredModel(id: "default"), DiscoveredModel(id: "opus"), DiscoveredModel(id: "haiku")]
        let claudeFallback = AgentBridge.chooseModel(for: .claude, requested: "claude-old", available: claudeModels)
        #expect(claudeFallback.model == "haiku")
        #expect(claudeFallback.fallbackFrom == "claude-old")

        let codexModels = [DiscoveredModel(id: "gpt-6.2-sol"), DiscoveredModel(id: "gpt-6.2-astra")]
        let codexFallback = AgentBridge.chooseModel(for: .codex, requested: "gpt-5-codex-mini", available: codexModels)
        #expect(codexFallback.model == "gpt-6.2-sol")
        #expect(codexFallback.fallbackFrom == "gpt-5-codex-mini")

        let ollamaModels = [DiscoveredModel(id: "qwen2.5:7b")]
        let ollamaExact = AgentBridge.chooseModel(for: .ollama, requested: "qwen2.5:7b", available: ollamaModels)
        #expect(ollamaExact.model == "qwen2.5:7b")
        #expect(ollamaExact.fallbackFrom == nil)
    }

    // MARK: - Helpers

    private func createTestPDF(at url: URL, text: String) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(url as CFURL, mediaBox: &mediaBox, nil))
        context.beginPDFPage(nil)
        let nsContext = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14)
        ]
        NSAttributedString(string: text, attributes: attributes).draw(at: NSPoint(x: 48, y: 700))
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
    }
}
