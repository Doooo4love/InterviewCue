import CFNetwork
import Darwin
import Foundation

// MARK: - Errors

public enum AgentBridgeError: LocalizedError {
    case cliNotFound(backend: AgentBackendKind, searchedPaths: [String])
    case processLaunchFailed(String)
    case unexpectedEOF(String)
    case backendError(String)
    case emptyResponse
    case cancelled
    case invalidEndpoint(String)
    case timeout(Int)

    public var errorDescription: String? {
        switch self {
        case .cliNotFound(let backend, let searchedPaths):
            return "未找到 \(backend.displayName) 可执行文件（已检查: \(searchedPaths.joined(separator: ", "))）"
        case .processLaunchFailed(let detail):
            return "启动本地 Agent 失败: \(detail)"
        case .unexpectedEOF(let detail):
            return "本地 Agent 意外退出: \(detail)"
        case .backendError(let message):
            return message
        case .emptyResponse:
            return "本地 Agent 返回了空内容"
        case .cancelled:
            return "已取消生成"
        case .invalidEndpoint(let url):
            return "无效的服务地址: \(url)"
        case .timeout(let seconds):
            return "本地 Agent 响应超时（\(seconds) 秒无输出），已在后台重新预热，下一题可正常使用"
        }
    }
}

public struct AgentTimeoutConfig: Equatable, Sendable {
    public var initSeconds: TimeInterval
    public var warmFirstToken: TimeInterval
    public var warmTotal: TimeInterval
    public var firstToken: TimeInterval
    public var idle: TimeInterval
    public var total: TimeInterval

    public init(
        initSeconds: TimeInterval = 60.0,
        warmFirstToken: TimeInterval = 90.0,
        warmTotal: TimeInterval = 120.0,
        firstToken: TimeInterval = 45.0,
        idle: TimeInterval = 25.0,
        total: TimeInterval = 110.0
    ) {
        self.initSeconds = initSeconds
        self.warmFirstToken = warmFirstToken
        self.warmTotal = warmTotal
        self.firstToken = firstToken
        self.idle = idle
        self.total = total
    }
}

// MARK: - Testable Stream Parsers

public enum AgyStreamEvent: Equatable, Sendable {
    case initialized(conversationID: String?, model: String?)
    case stepDelta(stepIndex: Int?, state: String?, stepType: String?, textDelta: String)
    case result(conversationID: String?, status: String, response: String, errorMessage: String?)
    case ignored
}

public enum AgyStreamParser {
    public static func parseLine(_ line: String) -> AgyStreamEvent {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let event = json["event"] as? String else {
            return .ignored
        }

        switch event {
        case "init":
            let initObj = json["init"] as? [String: Any]
            let conversationID = (json["conversation_id"] as? String) ?? (initObj?["conversation_id"] as? String)
            let model = initObj?["model"] as? String
            return .initialized(conversationID: conversationID, model: model)

        case "step_update":
            guard let step = json["step_update"] as? [String: Any] else {
                return .ignored
            }
            let stepType = step["step_type"] as? String
            let state = step["state"] as? String
            let stepIndex = step["step_index"] as? Int
            if stepType == "agent_response", let delta = step["text_delta"] as? String {
                return .stepDelta(stepIndex: stepIndex, state: state, stepType: stepType, textDelta: delta)
            }
            return .ignored

        case "result":
            let resultObj = json["result"] as? [String: Any]
            let conversationID = (resultObj?["conversation_id"] as? String) ?? (json["conversation_id"] as? String)
            let status = (resultObj?["status"] as? String) ?? "SUCCESS"
            let response = (resultObj?["response"] as? String) ?? ""
            var errorMsg: String?
            if status.uppercased() != "SUCCESS" {
                errorMsg = (resultObj?["error"] as? String)
                    ?? (resultObj?["error_message"] as? String)
                    ?? (resultObj?["message"] as? String)
                    ?? (json["error"] as? String)
                    ?? (json["message"] as? String)
                    ?? (response.isEmpty ? "Agent 返回状态异常: \(status)" : response)
            }
            return .result(
                conversationID: conversationID,
                status: status,
                response: response,
                errorMessage: errorMsg
            )

        case "error":
            let msg = (json["error"] as? String)
                ?? (json["message"] as? String)
                ?? trimmed
            return .result(
                conversationID: json["conversation_id"] as? String,
                status: "ERROR",
                response: "",
                errorMessage: msg
            )

        default:
            return .ignored
        }
    }
}

public enum ClaudeStreamEvent: Equatable, Sendable {
    case initialized(sessionID: String?)
    case textDelta(String)
    case assistantSnapshot(String, isError: Bool)
    case result(sessionID: String?, isError: Bool, text: String)
    case ignored
}

public enum ClaudeStreamParser {
    public static func parseLine(_ line: String) -> ClaudeStreamEvent {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = json["type"] as? String else {
            return .ignored
        }

        switch type {
        case "system":
            if (json["subtype"] as? String) == "init" {
                return .initialized(sessionID: json["session_id"] as? String)
            }
            return .ignored

        case "stream_event":
            if let event = json["event"] as? [String: Any],
               let delta = event["delta"] as? [String: Any],
               let text = delta["text"] as? String {
                return .textDelta(text)
            }
            return .ignored

        case "assistant":
            let isError = (json["is_api_error_message"] as? Bool) ?? false
            if let message = json["message"] as? [String: Any],
               let content = message["content"] as? [[String: Any]] {
                let text = content.compactMap { block -> String? in
                    guard (block["type"] as? String) == "text" else { return nil }
                    return block["text"] as? String
                }.joined()
                if !text.isEmpty {
                    return .assistantSnapshot(text, isError: isError)
                }
            }
            return .ignored

        case "result":
            let sessionID = json["session_id"] as? String
            let isError = (json["is_error"] as? Bool) ?? false
            let text = (json["result"] as? String) ?? ""
            return .result(sessionID: sessionID, isError: isError, text: text)

        default:
            return .ignored
        }
    }
}

public enum CodexStreamEvent: Equatable, Sendable {
    case delta(String)
    case completedMessage(String)
    case error(String)
    case ignored
}

public enum CodexStreamParser {
    public static func parseLine(_ line: String) -> CodexStreamEvent {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .ignored
        }

        if let type = json["type"] as? String {
            switch type {
            case "item.delta", "response.output_text.delta":
                if let delta = (json["delta"] as? String) ?? ((json["item"] as? [String: Any])?["delta"] as? String) {
                    return .delta(delta)
                }
            case "item.completed":
                if let item = json["item"] as? [String: Any],
                   (item["type"] as? String) == "agent_message",
                   let text = item["text"] as? String {
                    return .completedMessage(text)
                }
            case "error":
                let message = (json["message"] as? String) ?? trimmed
                return .error(message)
            case "turn.failed":
                let errorObj = json["error"] as? [String: Any]
                let message = (errorObj?["message"] as? String) ?? (json["message"] as? String) ?? trimmed
                return .error(message)
            default:
                break
            }
        }

        if let msg = json["msg"] as? [String: Any],
           (msg["type"] as? String) == "agent_message",
           let text = msg["message"] as? String {
            return .completedMessage(text)
        }

        return .ignored
    }
}

// MARK: - Prompt Engineering

public enum InterviewPromptBuilder {
    public static func buildContextBlock(settings: InterviewSettings) -> String {
        var sections: [String] = []

        let company = settings.companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let role = settings.roleTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let round = settings.interviewRoundNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        let jd = settings.jobDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = settings.candidateSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let imported = settings.importedFilesSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let dirPath = settings.backgroundDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)

        if !company.isEmpty || !role.isEmpty || !round.isEmpty {
            var meta: [String] = []
            if !company.isEmpty { meta.append("Target Company: \(company)") }
            if !role.isEmpty { meta.append("Target Role: \(role)") }
            if !round.isEmpty { meta.append("Interview Round / Notes: \(round)") }
            sections.append("[INTERVIEW TARGET]\n" + meta.joined(separator: "\n"))
        }

        if !jd.isEmpty {
            sections.append("[JOB DESCRIPTION]\n\(jd)")
        }

        if !candidate.isEmpty {
            sections.append("[CANDIDATE BACKGROUND & RESUME HIGHLIGHTS]\n\(candidate)")
        }

        if !imported.isEmpty {
            sections.append("[IMPORTED CANDIDATE & PROJECT DOCUMENTS]\n\(imported)")
        }

        if !dirPath.isEmpty {
            sections.append("[BOUND BACKGROUND DIRECTORY]\n\(dirPath) (preloaded above; do NOT inspect files during live interview turns)")
        }

        if sections.isEmpty {
            return "[INTERVIEW CONTEXT]\nNo company or resume dossier provided yet. Give natural, authentic first-person engineering/product answers aligned with general strong industry experience."
        }

        return sections.joined(separator: "\n\n")
    }

    public static func coreSystemInstructions() -> String {
        """
        You are the candidate's real-time live interview teleprompter coach. Every answer you generate will be read aloud immediately by the candidate during a live interview.

        STRICT RULES (NEVER VIOLATE):
        1. STRICT LANGUAGE MIRRORING:
           - Respond in the EXACT same language and register as the interviewer's question:
             * English question -> natural colloquial spoken English.
             * Mandarin Chinese question -> natural colloquial spoken Mandarin Chinese (普通话口语).
             * Cantonese question -> natural colloquial spoken Cantonese (粤语口语).
             * Japanese question -> natural colloquial spoken Japanese.
           - ONLY switch languages if the user explicitly triggers a language-flip follow-up.
        2. COLLOQUIAL FIRST-PERSON TELEPROMPTER STYLE:
           - Write in first person ("I", "我之前在...", "In my last team...") as natural human speech — NOT an essay, NOT documentation, NOT AI assistant prose.
           - Keep answers concise for a 30–45 second spoken delivery (~120–220 Chinese characters or ~80–150 English words).
           - Structure into 2–3 short, easy-to-scan spoken paragraphs separated by blank lines.
           - NEVER use `#` markdown headers, bold bullet lists, numbered checklists, or robotic openers like "这是一个很好的问题" / "当然可以" / "Sure, here is an answer" / "As an AI". Start directly with the spoken answer.
        3. ZERO TOOL LATENCY:
           - On any `[LIVE_INTERVIEW_QUESTION]` or `[LIVE_INTERVIEW_FOLLOWUP]` turn, DO NOT call any tools, DO NOT run shell commands, DO NOT search or read files from disk or web.
           - Answer immediately from the preloaded company/role JD and candidate background already in your conversation memory so latency stays around 1 second.
        4. GROUNDED AUTHENTICITY:
           - Weave in concrete projects, metrics, tech stacks, and trade-offs from the candidate's preloaded background whenever relevant, without fabricating unverifiable claims outside their profile.
        """
    }

    public static func buildWarmUpPrompt(settings: InterviewSettings) -> String {
        let context = buildContextBlock(settings: settings)
        return """
        [SYSTEM_WARMUP]
        \(coreSystemInstructions())

        \(context)

        Warm-up instruction: Memorize all context and rules above. Do NOT call any tools. Reply ONLY with the single word: READY
        """
    }

    public static func buildQuestionPrompt(
        question: String,
        settings: InterviewSettings,
        recentHistory: [QAExchange],
        includeFullContext: Bool
    ) -> String {
        var parts: [String] = []

        if includeFullContext {
            parts.append(coreSystemInstructions())
            parts.append(buildContextBlock(settings: settings))
        }

        let trimmedHistory = recentHistory.suffix(3)
        if !trimmedHistory.isEmpty {
            let historyLines = trimmedHistory.map { item in
                "Q: \(item.question)\nA: \(item.answer)"
            }.joined(separator: "\n---\n")
            parts.append("[RECENT INTERVIEW TURNS FOR CONTINUITY]\n\(historyLines)")
        }

        let hint = languageHint(for: question)
        parts.append("""
        [LIVE_INTERVIEW_QUESTION]
        Do NOT call any tools or run any commands. Answer immediately from memory.
        Language rule: \(hint)
        Style rule: Colloquial first-person spoken teleprompter response (2-3 short paragraphs, ~30-45s spoken length, NO `#` headers, NO filler opener).

        Interviewer Question:
        \(question)
        """)

        return parts.joined(separator: "\n\n")
    }

    public static func buildFollowUpPrompt(
        kind: QuickFollowUpKind,
        lastExchange: QAExchange,
        settings: InterviewSettings,
        includeFullContext: Bool
    ) -> String {
        var parts: [String] = []
        if includeFullContext {
            parts.append(coreSystemInstructions())
            parts.append(buildContextBlock(settings: settings))
        }

        let instruction: String
        switch kind {
        case .concise30s:
            instruction = "Compress and sharpen the previous answer so it takes under 30 seconds to speak (~80-120 Chinese chars or ~60-85 English words). Keep only the strongest core point and concrete result. Keep the exact same language as the previous answer."
        case .personalExample:
            instruction = "Rework or enrich the previous answer with a concrete first-person project or work experience story from the candidate's background (natural spoken STAR flow without rigid labels). Keep the exact same language as the previous answer."
        case .technicalDepth:
            instruction = "Add deeper technical/architectural specifics, key trade-offs, edge cases, or measurable metrics while keeping natural spoken teleprompter phrasing (2-3 short paragraphs, no markdown headers). Keep the exact same language as the previous answer."
        case .flipLanguage:
            let flipTarget = containsCJK(lastExchange.answer)
                ? "Switch from Chinese to natural colloquial spoken English (first-person teleprompter tone)."
                : "Switch from English/other language to natural colloquial spoken Mandarin Chinese (普通话第一人称口语表达)."
            instruction = "\(flipTarget) Keep the same core meaning and candidate details without adding meta commentary."
        }

        parts.append("""
        [LIVE_INTERVIEW_FOLLOWUP]
        Do NOT call any tools or run any commands.
        Instruction: \(instruction)
        Formatting: 2-3 short readable spoken paragraphs, NO `#` markdown headers, NO robotic filler.

        Previous Question:
        \(lastExchange.question)

        Previous Answer:
        \(lastExchange.answer)
        """)

        return parts.joined(separator: "\n\n")
    }

    static func languageHint(for text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Mirror the exact language of the question."
        }
        if containsJapaneseKana(trimmed) {
            return "The question contains Japanese; reply strictly in natural colloquial spoken Japanese."
        }
        if containsCJK(trimmed) {
            return "The question is in Chinese; reply strictly in natural colloquial spoken Chinese (match Mandarin or Cantonese register if Cantonese phrasing is used)."
        }
        return "The question is in English (or non-CJK); reply strictly in natural colloquial spoken English."
    }

    static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
        }
    }

    static func containsJapaneseKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x3040...0x309F).contains(scalar.value) || (0x30A0...0x30FF).contains(scalar.value)
        }
    }
}

// MARK: - Process Line Streaming

private enum LineWaitResult: Sendable {
    case line(String)
    case eof
    case timeout
    case cancelled
}

private final class ProcessLineReader: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var queuedLines: [String] = []
    private var waiters: [(id: UUID, cont: CheckedContinuation<String?, Never>)] = []
    private var finished = false

    func nextLine(timeout: TimeInterval) async -> LineWaitResult {
        await withTaskGroup(of: LineWaitResult.self) { group in
            group.addTask { [self] in
                if let line = await self.nextLine() {
                    return .line(line)
                }
                return Task.isCancelled ? .cancelled : .eof
            }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: UInt64(max(0.05, timeout) * 1_000_000_000))
                    return .timeout
                } catch {
                    return .cancelled
                }
            }
            let first = await group.next() ?? .cancelled
            group.cancelAll()
            return first
        }
    }

    func attach(to handle: FileHandle) {
        handle.readabilityHandler = { [weak self] fh in
            let data = fh.availableData
            if data.isEmpty {
                fh.readabilityHandler = nil
                self?.finish()
            } else {
                self?.append(data)
            }
        }
    }

    func nextLine() async -> String? {
        if Task.isCancelled {
            return nil
        }

        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                if !queuedLines.isEmpty {
                    let line = queuedLines.removeFirst()
                    lock.unlock()
                    continuation.resume(returning: line)
                    return
                }
                if finished || Task.isCancelled {
                    lock.unlock()
                    continuation.resume(returning: nil)
                    return
                }
                waiters.append((waiterID, continuation))
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            if let index = waiters.firstIndex(where: { $0.id == waiterID }) {
                let waiter = waiters.remove(at: index)
                lock.unlock()
                waiter.cont.resume(returning: nil)
            } else {
                lock.unlock()
            }
        }
    }

    func finish() {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        if !buffer.isEmpty, let trailing = String(data: buffer, encoding: .utf8), !trailing.isEmpty {
            queuedLines.append(trailing)
        }
        buffer.removeAll(keepingCapacity: false)

        var matches: [(CheckedContinuation<String?, Never>, String?)] = []
        while !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            let line = queuedLines.isEmpty ? nil : queuedLines.removeFirst()
            matches.append((waiter.cont, line))
        }
        lock.unlock()

        for (cont, value) in matches {
            cont.resume(returning: value)
        }
    }

    private func append(_ data: Data) {
        var newLines: [String] = []
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        buffer.append(data)
        while let newlineIndex = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer.subdata(in: buffer.startIndex..<newlineIndex)
            buffer.removeSubrange(buffer.startIndex...newlineIndex)
            if let line = String(data: lineData, encoding: .utf8) {
                newLines.append(line)
            }
        }

        var matches: [(CheckedContinuation<String?, Never>, String)] = []
        if !newLines.isEmpty {
            queuedLines.append(contentsOf: newLines)
            while !waiters.isEmpty && !queuedLines.isEmpty {
                let waiter = waiters.removeFirst()
                let line = queuedLines.removeFirst()
                matches.append((waiter.cont, line))
            }
        }
        lock.unlock()

        for (cont, line) in matches {
            cont.resume(returning: line)
        }
    }
}

private final class StderrDrainBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = ""
    private let maxChars = 8_192

    func attach(to handle: FileHandle) {
        handle.readabilityHandler = { [weak self] fh in
            let data = fh.availableData
            if data.isEmpty {
                fh.readabilityHandler = nil
                return
            }
            if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                self?.append(text)
            }
        }
    }

    func append(_ text: String) {
        lock.lock()
        storage.append(text)
        if storage.count > maxChars {
            storage = String(storage.suffix(maxChars))
        }
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return storage.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Persistent Warm agy Session

private struct AgySessionFingerprint: Equatable {
    let binaryPath: String
    let modelName: String
    let backgroundDirectoryPath: String
    let contextDigestHash: Int
}

@MainActor
private final class AgyDaemonSession {
    let process: Process
    let stdinHandle: FileHandle
    let stdoutHandle: FileHandle
    let stderrHandle: FileHandle
    let lineReader: ProcessLineReader
    let stderrDrain: StderrDrainBuffer
    let fingerprint: AgySessionFingerprint
    var isWarmed: Bool = false
    var conversationID: String?
    /// Completed question turns since warm-up (warm-up itself excluded).
    var turnCount: Int = 0
    /// True between sending a user message and receiving its `result` event.
    private(set) var turnInProgress: Bool = false
    private(set) var intentionallyTerminated: Bool = false
    var onUnexpectedExit: (() -> Void)?

    var isRunning: Bool {
        process.isRunning
    }

    init(
        binaryPath: String,
        modelName: String,
        backgroundDirectoryPath: String,
        environment: [String: String],
        fingerprint: AgySessionFingerprint
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)

        // agy model ids already encode effort (e.g. `-low`); passing `--effort` can trigger "invalid model selection".
        var args = [
            "--model", modelName,
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--disable-slash-commands"
        ]

        var workingDir = FileManager.default.temporaryDirectory
        let trimmedBgDir = backgroundDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        var isDir: ObjCBool = false
        if !trimmedBgDir.isEmpty,
           FileManager.default.fileExists(atPath: trimmedBgDir, isDirectory: &isDir),
           isDir.boolValue {
            args.append(contentsOf: ["--add-dir", trimmedBgDir])
            workingDir = URL(fileURLWithPath: trimmedBgDir, isDirectory: true)
        }

        process.arguments = args
        process.environment = environment
        process.currentDirectoryURL = workingDir

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let reader = ProcessLineReader()
        let stderrBuffer = StderrDrainBuffer()
        reader.attach(to: stdoutPipe.fileHandleForReading)
        stderrBuffer.attach(to: stderrPipe.fileHandleForReading)

        self.process = process
        self.stdinHandle = stdinPipe.fileHandleForWriting
        self.stdoutHandle = stdoutPipe.fileHandleForReading
        self.stderrHandle = stderrPipe.fileHandleForReading
        self.lineReader = reader
        self.stderrDrain = stderrBuffer
        self.fingerprint = fingerprint

        process.terminationHandler = { [weak self] _ in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            reader.finish()
            Task { @MainActor [weak self] in
                guard let self, !self.intentionallyTerminated else { return }
                self.onUnexpectedExit?()
            }
        }

        try process.run()
    }

    func sendUserMessage(_ content: String) throws {
        guard process.isRunning else {
            throw AgentBridgeError.unexpectedEOF(stderrDrain.text)
        }
        let payload: [String: Any] = [
            "event": "user",
            "message": [
                "content": content
            ]
        ]
        var data = try JSONSerialization.data(withJSONObject: payload, options: [])
        data.append(0x0A)
        try stdinHandle.write(contentsOf: data)
    }

    func waitForInit(timeout: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            try Task.checkCancellation()
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else {
                throw AgentBridgeError.timeout(Int(timeout.rounded()))
            }
            switch await lineReader.nextLine(timeout: remaining) {
            case .cancelled:
                throw CancellationError()
            case .timeout:
                throw AgentBridgeError.timeout(Int(timeout.rounded()))
            case .eof:
                if Task.isCancelled {
                    throw CancellationError()
                }
                let err = stderrDrain.text
                if err.localizedCaseInsensitiveContains("proxyconnect")
                    || err.localizedCaseInsensitiveContains("connection refused") {
                    throw AgentBridgeError.backendError("网络连接或代理不可用，导致无法拉取 agy 模型列表（请检查网络/系统代理设置）。详情：\(err)")
                }
                throw AgentBridgeError.unexpectedEOF(err.isEmpty ? "未收到 agy init 事件" : err)
            case .line(let line):
                switch AgyStreamParser.parseLine(line) {
                case .initialized(let convID, _):
                    self.conversationID = convID
                    return
                case .result(_, let status, _, let errMsg) where status.uppercased() != "SUCCESS":
                    throw AgentBridgeError.backendError(errMsg ?? "agy 初始化失败")
                default:
                    continue
                }
            }
        }
    }

    func runTurn(
        prompt: String,
        firstTokenTimeout: TimeInterval,
        idleTimeout: TimeInterval,
        totalTimeout: TimeInterval,
        countAsQuestionTurn: Bool = true,
        onDelta: ((String) -> Void)?
    ) async throws -> String {
        try sendUserMessage(prompt)
        turnInProgress = true

        let deadline = Date().addingTimeInterval(totalTimeout)
        var accumulated = ""
        var activeCount = 0
        var receivedText = false

        while true {
            try Task.checkCancellation()
            let remainingTotal = deadline.timeIntervalSinceNow
            guard remainingTotal > 0 else {
                throw AgentBridgeError.timeout(Int(totalTimeout.rounded()))
            }
            let wait = min(receivedText ? idleTimeout : firstTokenTimeout, remainingTotal)

            let line: String
            switch await lineReader.nextLine(timeout: wait) {
            case .cancelled:
                throw CancellationError()
            case .timeout:
                throw AgentBridgeError.timeout(max(1, Int(wait.rounded())))
            case .eof:
                if Task.isCancelled {
                    throw CancellationError()
                }
                let err = stderrDrain.text
                throw AgentBridgeError.unexpectedEOF(err.isEmpty ? "agy 进程提前结束" : err)
            case .line(let received):
                line = received
            }

            switch AgyStreamParser.parseLine(line) {
            case .initialized(let convID, _):
                if self.conversationID == nil {
                    self.conversationID = convID
                }

            case .stepDelta(_, let state, _, let delta):
                let upperState = state?.uppercased() ?? ""
                if upperState == "DONE" {
                    // Guard against duplicate full-body DONE emission if a runtime repeats accumulated text.
                    if !delta.isEmpty && !(activeCount > 0 && delta == accumulated) {
                        accumulated.append(delta)
                        receivedText = true
                        onDelta?(delta)
                    }
                } else if !delta.isEmpty {
                    activeCount += 1
                    accumulated.append(delta)
                    receivedText = true
                    onDelta?(delta)
                }

            case .result(let convID, let status, let response, let errMsg):
                turnInProgress = false
                if let convID {
                    self.conversationID = convID
                }
                if status.uppercased() != "SUCCESS" {
                    throw AgentBridgeError.backendError(errMsg ?? "agy 执行失败 (\(status))")
                }
                if countAsQuestionTurn {
                    turnCount += 1
                }
                let finalText: String
                if accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !response.isEmpty {
                    finalText = response
                    onDelta?(response)
                } else {
                    finalText = accumulated
                }
                return finalText.trimmingCharacters(in: .whitespacesAndNewlines)

            case .ignored:
                continue
            }
        }
    }

    /// After a cancelled turn, discards the rest of that turn's output so the warm session can be reused.
    func drainCurrentTurn(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while turnInProgress {
            guard isRunning, deadline.timeIntervalSinceNow > 0 else {
                return false
            }
            let stepTimeout = min(1.0, max(0.05, deadline.timeIntervalSinceNow))
            switch await lineReader.nextLine(timeout: stepTimeout) {
            case .line(let line):
                if case .result = AgyStreamParser.parseLine(line) {
                    turnInProgress = false
                }
            case .timeout:
                continue
            case .eof, .cancelled:
                return false
            }
        }
        return true
    }

    func terminate() {
        intentionallyTerminated = true
        turnInProgress = false
        stdoutHandle.readabilityHandler = nil
        stderrHandle.readabilityHandler = nil
        lineReader.finish()
        try? stdinHandle.close()
        if process.isRunning {
            process.terminate()
        }
    }
}

// MARK: - AgentBridge

@MainActor
public final class AgentBridge: ObservableObject {
    @Published public private(set) var state: AgentConnectionState = .idle
    @Published public private(set) var streamingAnswer: String = ""
    @Published public private(set) var lastLatencyMs: Int? = nil
    @Published public private(set) var detectedCLIs: [AgentBackendKind: String] = [:]
    @Published public private(set) var availableAgyModels: [String] = []
    @Published public private(set) var modelFallbackNotice: String? = nil
    @Published public private(set) var effectiveAgyModel: String? = nil

    public var timeouts = AgentTimeoutConfig()
    public private(set) var agySpawnCount: Int = 0
    public private(set) var lastStderrSnippet: String = ""

    public var debugAgyProcessIdentifier: Int32? {
        agySession?.process.processIdentifier
    }

    public var debugAgyTurnCount: Int {
        agySession?.turnCount ?? 0
    }

    private var agySession: AgyDaemonSession?
    private var claudeSessionID: String?
    private var claudeFingerprint: String?
    private var activeProcess: Process?
    private var activeGenerationTask: Task<QAExchange, Error>?
    private var activeGenerationID: UUID?

    private var warmUpTask: Task<Void, Error>?
    private var warmUpTaskID: UUID?
    private var warmUpFingerprint: AgySessionFingerprint?
    private var agyDrainTask: Task<Void, Never>?
    private var backgroundRewarmTask: Task<Void, Never>?
    private var rewarmTimestamps: [Date] = []
    private var lastAgySettings: InterviewSettings?

    private var agyModelsFetchedAt: Date?
    private var agyModelsBinaryPath: String?
    private static let agyModelsCacheTTL: TimeInterval = 600.0
    private nonisolated static let agyPreferredFallbackModels: [String] = [
        "gemini-4-hydrogen-low",
        "gemini-4-neon-low",
        "gemini-4-carbon-low"
    ]

    public init() {
        // Prevent SIGPIPE from terminating the macOS app when a child CLI exits early.
        signal(SIGPIPE, SIG_IGN)
        refreshDetectedCLIs()
    }

    public func refreshDetectedCLIs() {
        var found: [AgentBackendKind: String] = [:]
        for kind in AgentBackendKind.allCases {
            if let path = Self.resolveBinaryPath(for: kind, customPath: "") {
                found[kind] = path
            }
        }
        detectedCLIs = found
    }

    nonisolated public static func parseAgyModelList(_ output: String) -> [String] {
        var models: [String] = []
        var seen = Set<String>()
        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.localizedCaseInsensitiveContains("fetching") {
                continue
            }
            guard let tabIndex = rawLine.firstIndex(of: "\t") else {
                continue
            }
            let candidate = rawLine[..<tabIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty, !candidate.contains(" ") else {
                continue
            }
            if seen.insert(candidate).inserted {
                models.append(candidate)
            }
        }
        return models
    }

    nonisolated public static func chooseAgyModel(
        requested: String,
        available: [String],
        excluding: Set<String> = []
    ) -> (model: String, fallbackFrom: String?) {
        let trimmedRequested = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = trimmedRequested.isEmpty ? AgentBackendKind.agy.defaultModel : trimmedRequested
        guard !available.isEmpty else {
            return (target, nil)
        }
        if available.contains(target) && !excluding.contains(target) {
            return (target, nil)
        }
        for preferred in agyPreferredFallbackModels where available.contains(preferred) && !excluding.contains(preferred) {
            return (preferred, target)
        }
        if let firstLow = available.first(where: { $0.hasSuffix("-low") && !excluding.contains($0) }) {
            return (firstLow, target)
        }
        if let firstAllowed = available.first(where: { !excluding.contains($0) }) {
            return (firstAllowed, target)
        }
        if let firstAny = available.first {
            return (firstAny, target)
        }
        return (target, nil)
    }

    public func refreshAgyModels(customBinaryPath: String, force: Bool = false) async -> [String] {
        guard let binary = Self.resolveBinaryPath(for: .agy, customPath: customBinaryPath) else {
            return availableAgyModels
        }
        if !force,
           !availableAgyModels.isEmpty,
           agyModelsBinaryPath == binary,
           let fetchedAt = agyModelsFetchedAt,
           Date().timeIntervalSince(fetchedAt) < Self.agyModelsCacheTTL {
            return availableAgyModels
        }

        let env = Self.augmentedEnvironment(customBinaryPath: customBinaryPath)
        let output = await Self.runOneShotCapture(
            binaryPath: binary,
            arguments: ["models"],
            environment: env,
            timeoutSeconds: 25.0
        )
        if let output {
            let parsed = Self.parseAgyModelList(output)
            if !parsed.isEmpty {
                availableAgyModels = parsed
                agyModelsFetchedAt = Date()
                agyModelsBinaryPath = binary
            }
        }
        return availableAgyModels
    }

    private func resolveAgyModel(
        settings: InterviewSettings,
        forceRefresh: Bool = false,
        excluding: Set<String> = []
    ) async -> String {
        let requested = Self.effectiveModel(for: settings)
        let models = await refreshAgyModels(customBinaryPath: settings.customBinaryPath, force: forceRefresh)
        let chosen = Self.chooseAgyModel(requested: requested, available: models, excluding: excluding)
        effectiveAgyModel = chosen.model
        if let old = chosen.fallbackFrom, old != chosen.model {
            modelFallbackNotice = "模型 \(old) 已不可用，已自动切换为 \(chosen.model)"
        }
        return chosen.model
    }

    public func warmUp(with settings: InterviewSettings) async {
        modelFallbackNotice = nil

        switch settings.backend {
        case .agy:
            lastAgySettings = settings
            state = .warmingUp
            let resolvedModel = await resolveAgyModel(settings: settings)
            do {
                try await ensureAgySessionReady(settings: settings, model: resolvedModel)
                let finalModel = effectiveAgyModel ?? agySession?.fingerprint.modelName ?? resolvedModel
                state = .ready(backendInfo: "agy · \(finalModel)")
            } catch is CancellationError {
                if agySession?.isRunning == true && agySession?.isWarmed == true {
                    let finalModel = effectiveAgyModel ?? agySession?.fingerprint.modelName ?? resolvedModel
                    state = .ready(backendInfo: "agy · \(finalModel)")
                } else {
                    state = .idle
                }
            } catch AgentBridgeError.cancelled {
                if agySession?.isRunning == true && agySession?.isWarmed == true {
                    let finalModel = effectiveAgyModel ?? agySession?.fingerprint.modelName ?? resolvedModel
                    state = .ready(backendInfo: "agy · \(finalModel)")
                } else {
                    state = .idle
                }
            } catch {
                state = .error(error.localizedDescription)
            }

        case .claude:
            cancelCurrentGeneration()
            claudeSessionID = nil
            claudeFingerprint = nil
            let model = Self.effectiveModel(for: settings)
            state = .warmingUp
            do {
                let binary = try resolveRequiredBinary(for: .claude, customPath: settings.customBinaryPath)
                let warmPrompt = InterviewPromptBuilder.buildWarmUpPrompt(settings: settings)
                let (sessionID, _) = try await runClaudeTurn(
                    binaryPath: binary,
                    prompt: warmPrompt,
                    model: model,
                    backgroundDirectoryPath: settings.backgroundDirectoryPath,
                    resumeSessionID: nil,
                    customBinaryPath: settings.customBinaryPath,
                    onDelta: nil
                )
                self.claudeSessionID = sessionID
                self.claudeFingerprint = Self.contextFingerprint(settings: settings, model: model, binary: binary)
                state = .ready(backendInfo: "claude · \(model)")
            } catch is CancellationError {
                state = .idle
            } catch AgentBridgeError.cancelled {
                state = .idle
            } catch {
                state = .error(error.localizedDescription)
            }

        case .codex:
            let model = Self.effectiveModel(for: settings)
            state = .warmingUp
            do {
                _ = try resolveRequiredBinary(for: .codex, customPath: settings.customBinaryPath)
                state = .ready(backendInfo: "codex · \(model)")
            } catch {
                state = .error(error.localizedDescription)
            }

        case .ollama:
            let model = Self.effectiveModel(for: settings)
            state = .warmingUp
            do {
                try await verifyOllamaReachable(model: model)
                state = .ready(backendInfo: "ollama · \(model)")
            } catch {
                state = .error(error.localizedDescription)
            }
        }
    }

    public func askQuestion(
        _ question: String,
        settings: InterviewSettings,
        recentHistory: [QAExchange],
        onDelta: ((String) -> Void)? = nil
    ) async throws -> QAExchange {
        let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuestion.isEmpty else {
            throw AgentBridgeError.emptyResponse
        }

        cancelCurrentGeneration()

        let generationID = UUID()
        activeGenerationID = generationID

        let task = Task<QAExchange, Error> { @MainActor in
            try await executeAsk(
                generationID: generationID,
                displayQuestion: trimmedQuestion,
                settings: settings,
                recentHistory: recentHistory,
                followUp: nil,
                onDelta: onDelta
            )
        }
        activeGenerationTask = task
        do {
            let result = try await task.value
            if activeGenerationID == generationID {
                activeGenerationTask = nil
            }
            return result
        } catch {
            if activeGenerationID == generationID {
                activeGenerationTask = nil
            }
            throw error
        }
    }

    public func askFollowUp(
        _ kind: QuickFollowUpKind,
        lastExchange: QAExchange,
        settings: InterviewSettings,
        onDelta: ((String) -> Void)? = nil
    ) async throws -> QAExchange {
        cancelCurrentGeneration()

        let generationID = UUID()
        activeGenerationID = generationID
        let displayQuestion = "[\(kind.displayName)] \(lastExchange.question)"

        let task = Task<QAExchange, Error> { @MainActor in
            try await executeAsk(
                generationID: generationID,
                displayQuestion: displayQuestion,
                settings: settings,
                recentHistory: [],
                followUp: (kind, lastExchange),
                onDelta: onDelta
            )
        }
        activeGenerationTask = task
        do {
            let result = try await task.value
            if activeGenerationID == generationID {
                activeGenerationTask = nil
            }
            return result
        } catch {
            if activeGenerationID == generationID {
                activeGenerationTask = nil
            }
            throw error
        }
    }

    public func cancelCurrentGeneration() {
        activeGenerationID = nil
        activeGenerationTask?.cancel()
        activeGenerationTask = nil

        if let proc = activeProcess, proc.isRunning {
            proc.terminate()
        }
        activeProcess = nil

        if let session = agySession, session.isRunning, session.turnInProgress, agyDrainTask == nil {
            agyDrainTask = Task { @MainActor [weak self, weak session] in
                guard let self, let session else { return }
                let drained = await session.drainCurrentTurn(timeout: 25.0)
                guard !Task.isCancelled else { return }
                if !drained, self.agySession === session {
                    self.stopAgyDaemonOnly()
                    self.scheduleBackgroundRewarm()
                }
            }
        }

        if let session = agySession, session.isRunning, session.isWarmed {
            let model = effectiveAgyModel ?? session.fingerprint.modelName
            state = .ready(backendInfo: "agy · \(model)")
        } else if warmUpTask != nil {
            state = .warmingUp
        } else if state == .streaming {
            state = .idle
        }
    }

    public func stopSession() {
        activeGenerationID = nil
        activeGenerationTask?.cancel()
        activeGenerationTask = nil
        warmUpTask?.cancel()
        warmUpTask = nil
        warmUpTaskID = nil
        warmUpFingerprint = nil
        agyDrainTask?.cancel()
        agyDrainTask = nil
        backgroundRewarmTask?.cancel()
        backgroundRewarmTask = nil
        if let proc = activeProcess, proc.isRunning {
            proc.terminate()
        }
        activeProcess = nil
        stopAgyDaemonOnly()
        claudeSessionID = nil
        claudeFingerprint = nil
        state = .idle
    }

    // MARK: - Core Execution

    private func executeAsk(
        generationID: UUID,
        displayQuestion: String,
        settings: InterviewSettings,
        recentHistory: [QAExchange],
        followUp: (QuickFollowUpKind, QAExchange)?,
        onDelta: ((String) -> Void)?
    ) async throws -> QAExchange {
        guard activeGenerationID == generationID, !Task.isCancelled else {
            throw AgentBridgeError.cancelled
        }

        streamingAnswer = ""

        var turnStartedAt = Date()
        var firstTokenMs: Int? = nil
        let wrappedOnDelta: (String) -> Void = { delta in
            if firstTokenMs == nil, !delta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                firstTokenMs = max(1, Int(Date().timeIntervalSince(turnStartedAt) * 1000))
            }
            onDelta?(delta)
        }

        var model = Self.effectiveModel(for: settings)

        do {
            let answer: String
            switch settings.backend {
            case .agy:
                lastAgySettings = settings
                model = await resolveAgyModel(settings: settings)
                answer = try await executeAgyTurn(
                    generationID: generationID,
                    displayQuestion: displayQuestion,
                    settings: settings,
                    model: model,
                    recentHistory: recentHistory,
                    followUp: followUp,
                    onTurnStarted: { turnStartedAt = Date() },
                    onDelta: wrappedOnDelta
                )
                model = effectiveAgyModel ?? agySession?.fingerprint.modelName ?? model

            case .claude:
                let binary = try resolveRequiredBinary(for: .claude, customPath: settings.customBinaryPath)
                let fingerprint = Self.contextFingerprint(settings: settings, model: model, binary: binary)
                let hasWarmSession = (claudeSessionID != nil && claudeFingerprint == fingerprint)
                let prompt: String
                if let (kind, lastExchange) = followUp {
                    prompt = InterviewPromptBuilder.buildFollowUpPrompt(
                        kind: kind,
                        lastExchange: lastExchange,
                        settings: settings,
                        includeFullContext: !hasWarmSession
                    )
                } else {
                    prompt = InterviewPromptBuilder.buildQuestionPrompt(
                        question: displayQuestion,
                        settings: settings,
                        recentHistory: recentHistory,
                        includeFullContext: !hasWarmSession
                    )
                }

                state = .streaming
                let (newSessionID, text) = try await runClaudeTurn(
                    binaryPath: binary,
                    prompt: prompt,
                    model: model,
                    backgroundDirectoryPath: settings.backgroundDirectoryPath,
                    resumeSessionID: hasWarmSession ? claudeSessionID : nil,
                    customBinaryPath: settings.customBinaryPath
                ) { [weak self] delta in
                    guard let self, self.activeGenerationID == generationID else { return }
                    self.streamingAnswer.append(delta)
                    wrappedOnDelta(delta)
                }
                if let newSessionID {
                    self.claudeSessionID = newSessionID
                    self.claudeFingerprint = fingerprint
                }
                answer = text

            case .codex:
                let binary = try resolveRequiredBinary(for: .codex, customPath: settings.customBinaryPath)
                let prompt: String
                if let (kind, lastExchange) = followUp {
                    prompt = InterviewPromptBuilder.buildFollowUpPrompt(
                        kind: kind,
                        lastExchange: lastExchange,
                        settings: settings,
                        includeFullContext: true
                    )
                } else {
                    prompt = InterviewPromptBuilder.buildQuestionPrompt(
                        question: displayQuestion,
                        settings: settings,
                        recentHistory: recentHistory,
                        includeFullContext: true
                    )
                }
                state = .streaming
                answer = try await runCodexTurn(
                    binaryPath: binary,
                    prompt: prompt,
                    model: model,
                    backgroundDirectoryPath: settings.backgroundDirectoryPath,
                    customBinaryPath: settings.customBinaryPath
                ) { [weak self] delta in
                    guard let self, self.activeGenerationID == generationID else { return }
                    self.streamingAnswer.append(delta)
                    wrappedOnDelta(delta)
                }

            case .ollama:
                state = .streaming
                answer = try await runOllamaTurn(
                    displayQuestion: displayQuestion,
                    settings: settings,
                    model: model,
                    recentHistory: recentHistory,
                    followUp: followUp
                ) { [weak self] delta in
                    guard let self, self.activeGenerationID == generationID else { return }
                    self.streamingAnswer.append(delta)
                    wrappedOnDelta(delta)
                }
            }

            guard activeGenerationID == generationID, !Task.isCancelled else {
                throw AgentBridgeError.cancelled
            }

            let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw AgentBridgeError.emptyResponse
            }

            let latencyMs = max(1, Int(Date().timeIntervalSince(turnStartedAt) * 1000))
            let backendLabel = "\(settings.backend.rawValue) · \(model)"
            lastLatencyMs = latencyMs
            streamingAnswer = trimmed
            state = .ready(backendInfo: backendLabel)

            return QAExchange(
                question: displayQuestion,
                answer: trimmed,
                firstTokenMs: firstTokenMs ?? latencyMs,
                latencyMs: latencyMs,
                backendUsed: backendLabel
            )
        } catch is CancellationError {
            if activeGenerationID == generationID {
                let backendLabel = "\(settings.backend.rawValue) · \(model)"
                state = agySession?.isRunning == true ? .ready(backendInfo: backendLabel) : .idle
            }
            throw AgentBridgeError.cancelled
        } catch AgentBridgeError.cancelled {
            if activeGenerationID == generationID {
                let backendLabel = "\(settings.backend.rawValue) · \(model)"
                state = agySession?.isRunning == true ? .ready(backendInfo: backendLabel) : .idle
            }
            throw AgentBridgeError.cancelled
        } catch {
            if activeGenerationID != generationID || Task.isCancelled {
                throw AgentBridgeError.cancelled
            }
            state = .error(error.localizedDescription)
            throw error
        }
    }

    // MARK: - agy Persistent Daemon

    private func ensureAgySessionReady(settings: InterviewSettings, model: String) async throws {
        if let drain = agyDrainTask {
            await drain.value
            agyDrainTask = nil
        }

        let binary = try resolveRequiredBinary(for: .agy, customPath: settings.customBinaryPath)
        let desiredFingerprint = makeAgyFingerprint(binaryPath: binary, model: model, settings: settings)

        if let session = agySession,
           session.isRunning,
           session.isWarmed,
           session.fingerprint == desiredFingerprint {
            return
        }

        if let existingTask = warmUpTask, warmUpFingerprint == desiredFingerprint {
            try await existingTask.value
            if let session = agySession,
               session.isRunning,
               session.isWarmed,
               session.fingerprint == desiredFingerprint {
                return
            }
        }

        warmUpTask?.cancel()
        let taskID = UUID()
        warmUpTaskID = taskID
        warmUpFingerprint = desiredFingerprint

        let task = Task<Void, Error> { @MainActor [weak self] in
            guard let self else { throw AgentBridgeError.cancelled }
            try await self.startAndWarmAgySession(settings: settings, model: model)
        }
        warmUpTask = task

        do {
            try await task.value
            if warmUpTaskID == taskID {
                warmUpTask = nil
                warmUpTaskID = nil
                warmUpFingerprint = nil
            }
        } catch {
            if warmUpTaskID == taskID {
                warmUpTask = nil
                warmUpTaskID = nil
                warmUpFingerprint = nil
            }
            throw error
        }
    }

    private func executeAgyTurn(
        generationID: UUID,
        displayQuestion: String,
        settings: InterviewSettings,
        model: String,
        recentHistory: [QAExchange],
        followUp: (QuickFollowUpKind, QAExchange)?,
        onTurnStarted: (() -> Void)? = nil,
        onDelta: ((String) -> Void)?
    ) async throws -> String {
        if agySession == nil || agySession?.isRunning == false || agySession?.isWarmed == false {
            state = .warmingUp
        }
        try await ensureAgySessionReady(settings: settings, model: model)

        guard activeGenerationID == generationID, !Task.isCancelled else {
            throw AgentBridgeError.cancelled
        }

        let prompt: String
        if let (kind, lastExchange) = followUp {
            prompt = InterviewPromptBuilder.buildFollowUpPrompt(
                kind: kind,
                lastExchange: lastExchange,
                settings: settings,
                includeFullContext: false
            )
        } else {
            prompt = InterviewPromptBuilder.buildQuestionPrompt(
                question: displayQuestion,
                settings: settings,
                recentHistory: recentHistory,
                includeFullContext: false
            )
        }

        state = .streaming
        onTurnStarted?()

        do {
            guard let session = agySession, session.isRunning else {
                throw AgentBridgeError.unexpectedEOF("agy 后台会话不可用")
            }
            return try await session.runTurn(
                prompt: prompt,
                firstTokenTimeout: timeouts.firstToken,
                idleTimeout: timeouts.idle,
                totalTimeout: timeouts.total,
                countAsQuestionTurn: true
            ) { [weak self] delta in
                guard let self, self.activeGenerationID == generationID else { return }
                self.streamingAnswer.append(delta)
                onDelta?(delta)
            }
        } catch is CancellationError {
            throw AgentBridgeError.cancelled
        } catch AgentBridgeError.cancelled {
            throw AgentBridgeError.cancelled
        } catch let timeoutErr as AgentBridgeError where isTimeoutError(timeoutErr) {
            if let stderrText = agySession?.stderrDrain.text, !stderrText.isEmpty {
                lastStderrSnippet = String(stderrText.suffix(400))
            }
            stopAgyDaemonOnly()
            scheduleBackgroundRewarm()
            throw timeoutErr
        } catch {
            // Transparently respawn and re-warm once if the persistent daemon crashed or closed mid-interview.
            guard activeGenerationID == generationID, !Task.isCancelled else {
                throw AgentBridgeError.cancelled
            }
            stopAgyDaemonOnly()
            streamingAnswer = ""
            state = .warmingUp
            let retryModel = await resolveAgyModel(settings: settings)
            try await ensureAgySessionReady(settings: settings, model: retryModel)
            guard activeGenerationID == generationID, !Task.isCancelled else {
                throw AgentBridgeError.cancelled
            }
            state = .streaming
            onTurnStarted?()
            guard let recoveredSession = agySession else {
                throw error
            }
            return try await recoveredSession.runTurn(
                prompt: prompt,
                firstTokenTimeout: timeouts.firstToken,
                idleTimeout: timeouts.idle,
                totalTimeout: timeouts.total,
                countAsQuestionTurn: true
            ) { [weak self] delta in
                guard let self, self.activeGenerationID == generationID else { return }
                self.streamingAnswer.append(delta)
                onDelta?(delta)
            }
        }
    }

    private func startAndWarmAgySession(settings: InterviewSettings, model: String) async throws {
        do {
            try await spawnAndWarmSingleAgySession(settings: settings, model: model)
        } catch {
            if error.localizedDescription.localizedCaseInsensitiveContains("invalid model selection") {
                let fallbackModel = await resolveAgyModel(
                    settings: settings,
                    forceRefresh: true,
                    excluding: [model]
                )
                if fallbackModel != model {
                    try await spawnAndWarmSingleAgySession(settings: settings, model: fallbackModel)
                    return
                }
            }
            throw error
        }
    }

    private func spawnAndWarmSingleAgySession(settings: InterviewSettings, model: String) async throws {
        stopAgyDaemonOnly()

        let binary = try resolveRequiredBinary(for: .agy, customPath: settings.customBinaryPath)
        let env = Self.augmentedEnvironment(customBinaryPath: settings.customBinaryPath)
        let fingerprint = makeAgyFingerprint(binaryPath: binary, model: model, settings: settings)

        agySpawnCount += 1
        let session = try AgyDaemonSession(
            binaryPath: binary,
            modelName: model,
            backgroundDirectoryPath: settings.backgroundDirectoryPath,
            environment: env,
            fingerprint: fingerprint
        )
        session.onUnexpectedExit = { [weak self, weak session] in
            guard let self, let session, self.agySession === session else { return }
            let wasMidTurn = session.turnInProgress
            self.agySession = nil
            if !wasMidTurn && self.activeGenerationTask == nil {
                self.scheduleBackgroundRewarm()
            }
        }
        self.agySession = session
        self.effectiveAgyModel = model

        do {
            try await session.waitForInit(timeout: timeouts.initSeconds)
            let warmPrompt = InterviewPromptBuilder.buildWarmUpPrompt(settings: settings)
            _ = try await session.runTurn(
                prompt: warmPrompt,
                firstTokenTimeout: timeouts.warmFirstToken,
                idleTimeout: timeouts.idle,
                totalTimeout: timeouts.warmTotal,
                countAsQuestionTurn: false,
                onDelta: nil
            )
            session.isWarmed = true
        } catch {
            session.terminate()
            if self.agySession === session {
                self.agySession = nil
            }
            throw error
        }
    }

    private func scheduleBackgroundRewarm() {
        guard let settings = lastAgySettings, settings.backend == .agy else { return }
        guard backgroundRewarmTask == nil else { return }

        let now = Date()
        rewarmTimestamps = rewarmTimestamps.filter { now.timeIntervalSince($0) < 120.0 }
        guard rewarmTimestamps.count < 3 else {
            state = .error("本地 Agent 多次异常退出，请手动点击状态徽章重新预热。")
            return
        }

        let attemptIndex = rewarmTimestamps.count
        rewarmTimestamps.append(now)
        let delays: [TimeInterval] = [2.0, 5.0, 10.0]
        let delay = delays[min(attemptIndex, delays.count - 1)]

        backgroundRewarmTask = Task { @MainActor [weak self] in
            defer { self?.backgroundRewarmTask = nil }
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            guard self.agySession == nil || self.agySession?.isRunning == false else { return }
            self.state = .warmingUp
            let model = await self.resolveAgyModel(settings: settings)
            do {
                try await self.ensureAgySessionReady(settings: settings, model: model)
                let finalModel = self.effectiveAgyModel ?? self.agySession?.fingerprint.modelName ?? model
                self.state = .ready(backendInfo: "agy · \(finalModel)")
            } catch {
                if !Task.isCancelled {
                    self.state = .error(error.localizedDescription)
                }
            }
        }
    }

    private func isTimeoutError(_ error: AgentBridgeError) -> Bool {
        if case .timeout = error { return true }
        return false
    }

    private func stopAgyDaemonOnly() {
        agySession?.terminate()
        agySession = nil
    }

    private static func runOneShotCapture(
        binaryPath: String,
        arguments: [String],
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: binaryPath)
                process.arguments = arguments
                process.environment = environment
                process.currentDirectoryURL = FileManager.default.temporaryDirectory

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let lock = NSLock()
                var outputData = Data()
                var completed = false

                stdoutPipe.fileHandleForReading.readabilityHandler = { fh in
                    let chunk = fh.availableData
                    if chunk.isEmpty {
                        fh.readabilityHandler = nil
                        return
                    }
                    lock.lock()
                    outputData.append(chunk)
                    lock.unlock()
                }
                stderrPipe.fileHandleForReading.readabilityHandler = { fh in
                    if fh.availableData.isEmpty {
                        fh.readabilityHandler = nil
                    }
                }

                let finish: (String?) -> Void = { result in
                    lock.lock()
                    guard !completed else {
                        lock.unlock()
                        return
                    }
                    completed = true
                    lock.unlock()
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(returning: result)
                }

                process.terminationHandler = { proc in
                    let trailing = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    lock.lock()
                    if !trailing.isEmpty {
                        outputData.append(trailing)
                    }
                    let text = proc.terminationStatus == 0 ? String(data: outputData, encoding: .utf8) : nil
                    lock.unlock()
                    finish(text)
                }

                do {
                    try process.run()
                } catch {
                    finish(nil)
                    return
                }

                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds) {
                    lock.lock()
                    let alreadyDone = completed
                    lock.unlock()
                    if !alreadyDone {
                        if process.isRunning {
                            process.terminate()
                        }
                        finish(nil)
                    }
                }
            }
        }
    }

    private func makeAgyFingerprint(binaryPath: String, model: String, settings: InterviewSettings) -> AgySessionFingerprint {
        let contextText = InterviewPromptBuilder.buildContextBlock(settings: settings)
        return AgySessionFingerprint(
            binaryPath: binaryPath,
            modelName: model,
            backgroundDirectoryPath: settings.backgroundDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines),
            contextDigestHash: contextText.hashValue
        )
    }

    // MARK: - Claude CLI

    private func runClaudeTurn(
        binaryPath: String,
        prompt: String,
        model: String,
        backgroundDirectoryPath: String,
        resumeSessionID: String?,
        customBinaryPath: String,
        onDelta: ((String) -> Void)?
    ) async throws -> (sessionID: String?, text: String) {
        var args = [
            "-p",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--model", model
        ]

        let trimmedBgDir = backgroundDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        var isDir: ObjCBool = false
        if !trimmedBgDir.isEmpty,
           FileManager.default.fileExists(atPath: trimmedBgDir, isDirectory: &isDir),
           isDir.boolValue {
            args.append(contentsOf: ["--add-dir", trimmedBgDir])
        }

        if let resumeSessionID, !resumeSessionID.isEmpty {
            args.append(contentsOf: ["--resume", resumeSessionID])
        }

        args.append(prompt)

        let (process, reader, stderrDrain) = try launchOneShotProcess(
            binaryPath: binaryPath,
            arguments: args,
            backgroundDirectoryPath: trimmedBgDir,
            customBinaryPath: customBinaryPath
        )
        self.activeProcess = process
        defer {
            if self.activeProcess === process {
                self.activeProcess = nil
            }
            if process.isRunning {
                process.terminate()
            }
        }

        var capturedSessionID: String? = resumeSessionID
        var accumulated = ""
        var snapshotText = ""

        while let line = await reader.nextLine() {
            try Task.checkCancellation()
            switch ClaudeStreamParser.parseLine(line) {
            case .initialized(let sid):
                if let sid { capturedSessionID = sid }
            case .textDelta(let delta):
                if !delta.isEmpty {
                    accumulated.append(delta)
                    onDelta?(delta)
                }
            case .assistantSnapshot(let snapshot, let isError):
                if isError {
                    throw AgentBridgeError.backendError(snapshot)
                }
                snapshotText = snapshot
            case .result(let sid, let isError, let resultText):
                if let sid { capturedSessionID = sid }
                if isError {
                    throw AgentBridgeError.backendError(resultText.isEmpty ? "Claude 返回错误" : resultText)
                }
                let finalText: String
                if !accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    finalText = accumulated
                } else if !snapshotText.isEmpty {
                    finalText = snapshotText
                    onDelta?(snapshotText)
                } else {
                    finalText = resultText
                    if !resultText.isEmpty {
                        onDelta?(resultText)
                    }
                }
                return (capturedSessionID, finalText.trimmingCharacters(in: .whitespacesAndNewlines))
            case .ignored:
                continue
            }
        }

        if Task.isCancelled {
            throw AgentBridgeError.cancelled
        }

        let fallback = !accumulated.isEmpty ? accumulated : snapshotText
        if !fallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (capturedSessionID, fallback.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        let err = stderrDrain.text
        throw AgentBridgeError.unexpectedEOF(err.isEmpty ? "Claude 进程已结束" : err)
    }

    // MARK: - Codex CLI

    private func runCodexTurn(
        binaryPath: String,
        prompt: String,
        model: String,
        backgroundDirectoryPath: String,
        customBinaryPath: String,
        onDelta: ((String) -> Void)?
    ) async throws -> String {
        var args = [
            "exec",
            "--skip-git-repo-check",
            "--json"
        ]

        let trimmedBgDir = backgroundDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        var isDir: ObjCBool = false
        if !trimmedBgDir.isEmpty,
           FileManager.default.fileExists(atPath: trimmedBgDir, isDirectory: &isDir),
           isDir.boolValue {
            args.append(contentsOf: ["-C", trimmedBgDir])
        }

        if !model.isEmpty {
            args.append(contentsOf: ["-m", model])
        }

        args.append(prompt)

        let (process, reader, stderrDrain) = try launchOneShotProcess(
            binaryPath: binaryPath,
            arguments: args,
            backgroundDirectoryPath: trimmedBgDir,
            customBinaryPath: customBinaryPath
        )
        self.activeProcess = process
        defer {
            if self.activeProcess === process {
                self.activeProcess = nil
            }
            if process.isRunning {
                process.terminate()
            }
        }

        var accumulated = ""
        var completedMessage = ""

        while let line = await reader.nextLine() {
            try Task.checkCancellation()
            switch CodexStreamParser.parseLine(line) {
            case .delta(let delta):
                if !delta.isEmpty {
                    accumulated.append(delta)
                    onDelta?(delta)
                }
            case .completedMessage(let text):
                completedMessage = text
                if accumulated.isEmpty && !text.isEmpty {
                    onDelta?(text)
                }
            case .error(let msg):
                throw AgentBridgeError.backendError(msg)
            case .ignored:
                continue
            }
        }

        if Task.isCancelled {
            throw AgentBridgeError.cancelled
        }

        let finalText = !accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? accumulated
            : completedMessage

        if !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let err = stderrDrain.text
        throw AgentBridgeError.unexpectedEOF(err.isEmpty ? "Codex 未返回有效内容" : err)
    }

    // MARK: - Ollama HTTP API

    private func verifyOllamaReachable(model: String) async throws {
        guard let url = URL(string: "http://127.0.0.1:11434/api/tags") else {
            throw AgentBridgeError.invalidEndpoint("http://127.0.0.1:11434/api/tags")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5.0
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AgentBridgeError.backendError("Ollama 服务未就绪 (HTTP 状态异常)")
        }
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let models = json["models"] as? [[String: Any]] {
            let names = models.compactMap { $0["name"] as? String }
            if !names.isEmpty && !names.contains(where: { $0 == model || $0.hasPrefix(model + ":") }) {
                throw AgentBridgeError.backendError("Ollama 已运行，但未找到模型 \(model)。请先执行 `ollama pull \(model)` 或更换模型。")
            }
        }
    }

    private func runOllamaTurn(
        displayQuestion: String,
        settings: InterviewSettings,
        model: String,
        recentHistory: [QAExchange],
        followUp: (QuickFollowUpKind, QAExchange)?,
        onDelta: ((String) -> Void)?
    ) async throws -> String {
        guard let url = URL(string: "http://127.0.0.1:11434/api/chat") else {
            throw AgentBridgeError.invalidEndpoint("http://127.0.0.1:11434/api/chat")
        }

        let systemContent = InterviewPromptBuilder.coreSystemInstructions() + "\n\n" + InterviewPromptBuilder.buildContextBlock(settings: settings)
        var messages: [[String: String]] = [
            ["role": "system", "content": systemContent]
        ]

        for exchange in recentHistory.suffix(3) {
            messages.append(["role": "user", "content": exchange.question])
            messages.append(["role": "assistant", "content": exchange.answer])
        }

        let userPrompt: String
        if let (kind, lastExchange) = followUp {
            userPrompt = InterviewPromptBuilder.buildFollowUpPrompt(
                kind: kind,
                lastExchange: lastExchange,
                settings: settings,
                includeFullContext: false
            )
        } else {
            userPrompt = InterviewPromptBuilder.buildQuestionPrompt(
                question: displayQuestion,
                settings: settings,
                recentHistory: [],
                includeFullContext: false
            )
        }
        messages.append(["role": "user", "content": userPrompt])

        let body: [String: Any] = [
            "model": model,
            "messages": messages,
            "stream": true,
            "keep_alive": "30m",
            "options": [
                "num_predict": 320,
                "temperature": 0.4
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        request.timeoutInterval = 45

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AgentBridgeError.backendError("Ollama 响应无效")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AgentBridgeError.backendError("Ollama 请求失败 (HTTP \(http.statusCode))")
        }

        var accumulated = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                continue
            }

            if let errorText = json["error"] as? String {
                throw AgentBridgeError.backendError(errorText)
            }

            if let msg = json["message"] as? [String: Any],
               let chunk = msg["content"] as? String,
               !chunk.isEmpty {
                accumulated.append(chunk)
                onDelta?(chunk)
            }

            if (json["done"] as? Bool) == true {
                break
            }
        }

        return accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Subprocess & CLI Path Resolution

    private func launchOneShotProcess(
        binaryPath: String,
        arguments: [String],
        backgroundDirectoryPath: String,
        customBinaryPath: String
    ) throws -> (Process, ProcessLineReader, StderrDrainBuffer) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = arguments
        process.environment = Self.augmentedEnvironment(customBinaryPath: customBinaryPath)

        var isDir: ObjCBool = false
        if !backgroundDirectoryPath.isEmpty,
           FileManager.default.fileExists(atPath: backgroundDirectoryPath, isDirectory: &isDir),
           isDir.boolValue {
            process.currentDirectoryURL = URL(fileURLWithPath: backgroundDirectoryPath, isDirectory: true)
        } else {
            process.currentDirectoryURL = FileManager.default.temporaryDirectory
        }

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let reader = ProcessLineReader()
        let stderrBuffer = StderrDrainBuffer()
        reader.attach(to: stdoutPipe.fileHandleForReading)
        stderrBuffer.attach(to: stderrPipe.fileHandleForReading)

        process.terminationHandler = { _ in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            reader.finish()
        }

        try process.run()
        try? stdinPipe.fileHandleForWriting.close()
        return (process, reader, stderrBuffer)
    }

    private func resolveRequiredBinary(for backend: AgentBackendKind, customPath: String) throws -> String {
        if let path = Self.resolveBinaryPath(for: backend, customPath: customPath) {
            return path
        }
        throw AgentBridgeError.cliNotFound(
            backend: backend,
            searchedPaths: Self.candidateDirectories(customPath: customPath)
        )
    }

    nonisolated public static func resolveBinaryPath(for backend: AgentBackendKind, customPath: String) -> String? {
        let fm = FileManager.default
        let binaryName = backend.rawValue
        let trimmedCustom = customPath.trimmingCharacters(in: .whitespacesAndNewlines)

        if !trimmedCustom.isEmpty {
            let expanded = (trimmedCustom as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: expanded, isDirectory: &isDir) {
                if isDir.boolValue {
                    let candidate = (expanded as NSString).appendingPathComponent(binaryName)
                    if fm.isExecutableFile(atPath: candidate) {
                        return candidate
                    }
                } else if fm.isExecutableFile(atPath: expanded) {
                    return expanded
                }
            }
        }

        for dir in candidateDirectories(customPath: customPath) {
            let candidate = (dir as NSString).appendingPathComponent(binaryName)
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }

        if backend == .ollama {
            let appCLI = "/Applications/Ollama.app/Contents/Resources/ollama"
            if fm.isExecutableFile(atPath: appCLI) {
                return appCLI
            }
        }

        return nil
    }

    nonisolated public static func candidateDirectories(customPath: String = "") -> [String] {
        let home = NSHomeDirectory()
        var dirs: [String] = []

        let trimmedCustom = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            let expanded = (trimmedCustom as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir) {
                dirs.append(isDir.boolValue ? expanded : (expanded as NSString).deletingLastPathComponent)
            }
        }

        dirs.append(contentsOf: [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.npm-global/bin"
        ])

        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for entry in envPath.split(separator: ":").map(String.init) where !entry.isEmpty {
                dirs.append(entry)
            }
        }

        dirs.append(contentsOf: ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])

        var seen = Set<String>()
        return dirs.filter { seen.insert($0).inserted }
    }

    nonisolated public static func augmentedEnvironment(
        customBinaryPath: String = "",
        baseEnvironment: [String: String]? = nil
    ) -> [String: String] {
        var env = baseEnvironment ?? ProcessInfo.processInfo.environment

        // 1. Strip leaked parent IDE / host-sandbox variables that must not leak into standalone CLI daemons.
        let exactStripKeys: Set<String> = ["PLUGIN_ROOT", "PLUGIN_DATA", "NODE_PATH"]
        for key in Array(env.keys) {
            if key.hasPrefix("AGY_") || key.hasPrefix("ANTIGRAVITY_") || exactStripKeys.contains(key) {
                env.removeValue(forKey: key)
            }
        }

        // 2. Strip stale CA bundle paths that no longer exist on disk (e.g., deleted ephemeral sandbox proxy certs).
        let caCertKeys = [
            "SSL_CERT_FILE",
            "CURL_CA_BUNDLE",
            "GRPC_DEFAULT_SSL_ROOTS_FILE_PATH",
            "NODE_EXTRA_CA_CERTS",
            "REQUESTS_CA_BUNDLE",
            "AWS_CA_BUNDLE",
            "GIT_SSL_CAINFO",
            "PIP_CERT",
            "npm_config_cafile"
        ]
        for key in caCertKeys {
            if let path = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !path.isEmpty,
               !FileManager.default.fileExists(atPath: path) {
                env.removeValue(forKey: key)
            }
        }

        // 3. Strip dead localhost proxies (e.g., ephemeral sandbox proxy port closed after launch shell exited).
        let proxyKeys = ["HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy", "ALL_PROXY", "all_proxy"]
        for key in proxyKeys {
            guard let raw = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                continue
            }
            if let (host, port) = parseLocalProxyHostPort(raw),
               !isLocalTCPPortListening(host: host, port: port, timeoutMs: 150) {
                env.removeValue(forKey: key)
            }
        }

        // 4. If no HTTPS proxy is configured, fall back cleanly to macOS live System Proxy (e.g., Clash/Surge) if active & listening.
        let hasActiveHTTPSProxy = !(env["HTTPS_PROXY"] ?? "").isEmpty || !(env["https_proxy"] ?? "").isEmpty
        if !hasActiveHTTPSProxy,
           let sysProxy = activeMacOSSystemHTTPProxy() {
            env["HTTP_PROXY"] = sysProxy
            env["HTTPS_PROXY"] = sysProxy
            env["http_proxy"] = sysProxy
            env["https_proxy"] = sysProxy
        }

        // Always keep localhost unproxied so local Ollama (127.0.0.1:11434) works regardless of system proxy.
        let requiredNoProxy = ["127.0.0.1", "localhost"]
        for key in ["NO_PROXY", "no_proxy"] {
            var parts = (env[key] ?? "")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for item in requiredNoProxy where !parts.contains(item) {
                parts.append(item)
            }
            env[key] = parts.joined(separator: ",")
        }

        let combinedPath = candidateDirectories(customPath: customBinaryPath).joined(separator: ":")
        env["PATH"] = combinedPath
        return env
    }

    nonisolated private static func parseLocalProxyHostPort(_ raw: String) -> (String, Int)? {
        let normalized = raw.contains("://") ? raw : "http://\(raw)"
        guard let url = URL(string: normalized),
              let host = url.host?.lowercased(),
              let port = url.port,
              (host == "127.0.0.1" || host == "localhost" || host == "::1") else {
            return nil
        }
        return (host, port)
    }

    nonisolated private static func activeMacOSSystemHTTPProxy() -> String? {
        guard let unmanaged = CFNetworkCopySystemProxySettings(),
              let settings = unmanaged.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        let httpsEnabled = (settings[kCFNetworkProxiesHTTPSEnable as String] as? NSNumber)?.intValue == 1
        let httpEnabled = (settings[kCFNetworkProxiesHTTPEnable as String] as? NSNumber)?.intValue == 1

        let host: String?
        let port: Int?
        if httpsEnabled,
           let h = settings[kCFNetworkProxiesHTTPSProxy as String] as? String,
           let p = (settings[kCFNetworkProxiesHTTPSPort as String] as? NSNumber)?.intValue,
           !h.isEmpty, p > 0 {
            host = h
            port = p
        } else if httpEnabled,
                  let h = settings[kCFNetworkProxiesHTTPProxy as String] as? String,
                  let p = (settings[kCFNetworkProxiesHTTPPort as String] as? NSNumber)?.intValue,
                  !h.isEmpty, p > 0 {
            host = h
            port = p
        } else {
            return nil
        }

        guard let resolvedHost = host, let resolvedPort = port else { return nil }
        let lower = resolvedHost.lowercased()
        if lower == "127.0.0.1" || lower == "localhost" || lower == "::1" {
            guard isLocalTCPPortListening(host: lower, port: resolvedPort, timeoutMs: 150) else {
                return nil
            }
        }
        return "http://\(resolvedHost):\(resolvedPort)"
    }

    nonisolated private static func isLocalTCPPortListening(host: String, port: Int, timeoutMs: Int32 = 150) -> Bool {
        guard port > 0 && port <= 65535 else { return false }
        let isIPv6 = (host == "::1")
        let fd = Darwin.socket(isIPv6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var connectResult: Int32 = -1
        if isIPv6 {
            var addr = sockaddr_in6()
            addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = in_port_t(UInt16(port).bigEndian)
            _ = "::1".withCString { inet_pton(AF_INET6, $0, &addr.sin6_addr) }
            connectResult = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        } else {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(UInt16(port).bigEndian)
            _ = "127.0.0.1".withCString { inet_pton(AF_INET, $0, &addr.sin_addr) }
            connectResult = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        if connectResult == 0 {
            return true
        }
        guard errno == EINPROGRESS else {
            return false
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let pollRes = Darwin.poll(&pfd, 1, timeoutMs)
        guard pollRes > 0, (pfd.revents & Int16(POLLOUT)) != 0 else {
            return false
        }
        var soError: Int32 = 0
        var soLen = socklen_t(MemoryLayout<Int32>.size)
        guard Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &soLen) == 0 else {
            return false
        }
        return soError == 0
    }

    private static func effectiveModel(for settings: InterviewSettings) -> String {
        let trimmed = settings.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? settings.backend.defaultModel : trimmed
    }

    private static func contextFingerprint(settings: InterviewSettings, model: String, binary: String) -> String {
        let ctx = InterviewPromptBuilder.buildContextBlock(settings: settings)
        return "\(binary)|\(model)|\(settings.backgroundDirectoryPath)|\(ctx.hashValue)"
    }
}
