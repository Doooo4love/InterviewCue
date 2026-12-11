import Foundation

public enum AgentBackendKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case agy
    case codex
    case claude
    case ollama

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .agy:
            return "Antigravity CLI (agy)"
        case .codex:
            return "Codex CLI (codex)"
        case .claude:
            return "Claude Code (claude)"
        case .ollama:
            return "Ollama 本地模型"
        }
    }

    public var defaultModel: String {
        switch self {
        case .agy:
            return "gemini-4-hydrogen-low"
        case .codex:
            return "gpt-5-codex-mini"
        case .claude:
            return "haiku"
        case .ollama:
            return "qwen2.5:7b"
        }
    }

    public var suggestedModels: [String] {
        switch self {
        case .agy:
            return [
                "gemini-4-hydrogen-low",
                "gemini-4-neon-low",
                "gemini-4-carbon-low",
                "gemini-4-hydrogen-medium",
                "gemini-4-neon-medium"
            ]
        case .codex:
            return [
                "gpt-5-codex-mini",
                "gpt-5-codex",
                "o4-mini"
            ]
        case .claude:
            return [
                "haiku",
                "sonnet"
            ]
        case .ollama:
            return [
                "qwen2.5:7b",
                "qwen2.5:14b",
                "llama3.1:8b",
                "gemma3:4b"
            ]
        }
    }
}

public enum AudioSourceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case systemAudio
    case microphone
    case both

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .systemAudio:
            return "系统音频（考官语音）"
        case .microphone:
            return "麦克风"
        case .both:
            return "系统音频 + 麦克风"
        }
    }
}

public enum ASRMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case zhCN = "zh-CN"
    case enUS = "en-US"
    case zhHK = "zh-HK"
    case jaJP = "ja-JP"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .zhCN:
            return "中"
        case .enUS:
            return "EN"
        case .zhHK:
            return "粤"
        case .jaJP:
            return "日"
        }
    }

    public var displayName: String {
        switch self {
        case .zhCN:
            return "普通话 (zh-CN)"
        case .enUS:
            return "English (en-US)"
        case .zhHK:
            return "粤语 (zh-HK)"
        case .jaJP:
            return "日本語 (ja-JP)"
        }
    }
}

public enum QuickFollowUpKind: String, CaseIterable, Identifiable, Sendable {
    case concise30s
    case personalExample
    case technicalDepth
    case flipLanguage

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .concise30s:
            return "精简到30秒"
        case .personalExample:
            return "结合我经历举例"
        case .technicalDepth:
            return "补充核心细节"
        case .flipLanguage:
            return "中/英切换"
        }
    }
}

public struct InterviewSettings: Codable, Equatable, Sendable {
    public var companyName: String
    public var roleTitle: String
    public var jobDescription: String
    public var interviewRoundNotes: String
    public var candidateSummary: String
    public var importedFilesSummary: String
    public var backgroundDirectoryPath: String
    public var backend: AgentBackendKind
    public var modelName: String
    public var customBinaryPath: String
    public var audioSource: AudioSourceMode
    public var asrMode: ASRMode
    public var autoAnswerOnPause: Bool
    public var pauseThresholdSeconds: Double
    public var overlayOpacity: Double
    public var answerFontSize: Double
    public var excludeFromScreenCapture: Bool

    public init(
        companyName: String = "",
        roleTitle: String = "",
        jobDescription: String = "",
        interviewRoundNotes: String = "",
        candidateSummary: String = "",
        importedFilesSummary: String = "",
        backgroundDirectoryPath: String = "",
        backend: AgentBackendKind = .agy,
        modelName: String = "gemini-4-hydrogen-low",
        customBinaryPath: String = "",
        audioSource: AudioSourceMode = .systemAudio,
        asrMode: ASRMode = .zhCN,
        autoAnswerOnPause: Bool = true,
        pauseThresholdSeconds: Double = 1.4,
        overlayOpacity: Double = 0.94,
        answerFontSize: Double = 17.0,
        excludeFromScreenCapture: Bool = true
    ) {
        self.companyName = companyName
        self.roleTitle = roleTitle
        self.jobDescription = jobDescription
        self.interviewRoundNotes = interviewRoundNotes
        self.candidateSummary = candidateSummary
        self.importedFilesSummary = importedFilesSummary
        self.backgroundDirectoryPath = backgroundDirectoryPath
        self.backend = backend
        self.modelName = modelName
        self.customBinaryPath = customBinaryPath
        self.audioSource = audioSource
        self.asrMode = asrMode
        self.autoAnswerOnPause = autoAnswerOnPause
        self.pauseThresholdSeconds = pauseThresholdSeconds
        self.overlayOpacity = overlayOpacity
        self.answerFontSize = answerFontSize
        self.excludeFromScreenCapture = excludeFromScreenCapture
    }

    private enum CodingKeys: String, CodingKey {
        case companyName
        case roleTitle
        case jobDescription
        case interviewRoundNotes
        case candidateSummary
        case importedFilesSummary
        case backgroundDirectoryPath
        case backend
        case modelName
        case customBinaryPath
        case audioSource
        case asrMode
        case autoAnswerOnPause
        case pauseThresholdSeconds
        case overlayOpacity
        case answerFontSize
        case excludeFromScreenCapture
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = InterviewSettings()
        self.companyName = try container.decodeIfPresent(String.self, forKey: .companyName) ?? defaults.companyName
        self.roleTitle = try container.decodeIfPresent(String.self, forKey: .roleTitle) ?? defaults.roleTitle
        self.jobDescription = try container.decodeIfPresent(String.self, forKey: .jobDescription) ?? defaults.jobDescription
        self.interviewRoundNotes = try container.decodeIfPresent(String.self, forKey: .interviewRoundNotes) ?? defaults.interviewRoundNotes
        self.candidateSummary = try container.decodeIfPresent(String.self, forKey: .candidateSummary) ?? defaults.candidateSummary
        self.importedFilesSummary = try container.decodeIfPresent(String.self, forKey: .importedFilesSummary) ?? defaults.importedFilesSummary
        self.backgroundDirectoryPath = try container.decodeIfPresent(String.self, forKey: .backgroundDirectoryPath) ?? defaults.backgroundDirectoryPath
        self.backend = try container.decodeIfPresent(AgentBackendKind.self, forKey: .backend) ?? defaults.backend
        self.modelName = try container.decodeIfPresent(String.self, forKey: .modelName) ?? defaults.modelName
        self.customBinaryPath = try container.decodeIfPresent(String.self, forKey: .customBinaryPath) ?? defaults.customBinaryPath
        self.audioSource = try container.decodeIfPresent(AudioSourceMode.self, forKey: .audioSource) ?? defaults.audioSource
        self.asrMode = try container.decodeIfPresent(ASRMode.self, forKey: .asrMode) ?? defaults.asrMode
        self.autoAnswerOnPause = try container.decodeIfPresent(Bool.self, forKey: .autoAnswerOnPause) ?? defaults.autoAnswerOnPause
        self.pauseThresholdSeconds = try container.decodeIfPresent(Double.self, forKey: .pauseThresholdSeconds) ?? defaults.pauseThresholdSeconds
        self.overlayOpacity = try container.decodeIfPresent(Double.self, forKey: .overlayOpacity) ?? defaults.overlayOpacity
        self.answerFontSize = try container.decodeIfPresent(Double.self, forKey: .answerFontSize) ?? defaults.answerFontSize
        self.excludeFromScreenCapture = try container.decodeIfPresent(Bool.self, forKey: .excludeFromScreenCapture) ?? defaults.excludeFromScreenCapture
    }
}

public enum AgentConnectionState: Equatable, Sendable {
    case idle
    case warmingUp
    case ready(backendInfo: String)
    case streaming
    case error(String)

    public var statusText: String {
        switch self {
        case .idle:
            return "未预热"
        case .warmingUp:
            return "正在预热本地 Agent…"
        case .ready(let backendInfo):
            return "已就绪 · \(backendInfo)"
        case .streaming:
            return "正在生成口语提词…"
        case .error(let message):
            return "错误: \(message)"
        }
    }

    public var isBusy: Bool {
        switch self {
        case .warmingUp, .streaming:
            return true
        case .idle, .ready, .error:
            return false
        }
    }
}

public enum TeleprompterEntryStatus: Equatable, Sendable {
    case queued
    case streaming
    case done
    case interrupted
    case failed(String)
}

/// One question + reference answer card in the scrolling teleprompter feed.
public struct TeleprompterEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var question: String
    public var answer: String
    public var status: TeleprompterEntryStatus
    public var backendBadge: String
    public var firstTokenDisplay: String
    public var latencyDisplay: String
    public var timestamp: Date

    public init(
        id: UUID = UUID(),
        question: String,
        answer: String = "",
        status: TeleprompterEntryStatus,
        backendBadge: String = "",
        firstTokenDisplay: String = "",
        latencyDisplay: String = "",
        timestamp: Date = Date()
    ) {
        self.id = id
        self.question = question
        self.answer = answer
        self.status = status
        self.backendBadge = backendBadge
        self.firstTokenDisplay = firstTokenDisplay
        self.latencyDisplay = latencyDisplay
        self.timestamp = timestamp
    }
}

public struct QAExchange: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var question: String
    public var answer: String
    public var firstTokenMs: Int?
    public var latencyMs: Int?
    public var backendUsed: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        question: String,
        answer: String,
        firstTokenMs: Int? = nil,
        latencyMs: Int? = nil,
        backendUsed: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.question = question
        self.answer = answer
        self.firstTokenMs = firstTokenMs
        self.latencyMs = latencyMs
        self.backendUsed = backendUsed
    }
}
