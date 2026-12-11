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
            return AppLocalization.t("Ollama 本地模型", "Ollama (Local)")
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

public struct DiscoveredModel: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let displayName: String?
    public let detail: String?

    public init(id: String, displayName: String? = nil, detail: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.detail = detail
    }

    /// Compact pill text shown in the Settings UI.
    public var pillLabel: String {
        if let displayName,
           !displayName.isEmpty,
           displayName.caseInsensitiveCompare(id) != .orderedSame {
            return "\(id) (\(displayName))"
        }
        return id
    }
}

public enum ModelDiscoveryState: Equatable, Sendable {
    case idle
    case loading
    case loaded(count: Int, source: String)
    case unavailable(reason: String)
}

public enum AudioSourceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case systemAudio
    case microphone
    case both

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .systemAudio:
            return AppLocalization.t("系统音频（考官语音）", "System Audio (Interviewer)")
        case .microphone:
            return AppLocalization.t("麦克风", "Microphone")
        case .both:
            return AppLocalization.t("系统音频 + 麦克风", "System Audio + Mic")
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
            return AppLocalization.t("普通话 (zh-CN)", "Mandarin (zh-CN)")
        case .enUS:
            return "English (en-US)"
        case .zhHK:
            return AppLocalization.t("粤语 (zh-HK)", "Cantonese (zh-HK)")
        case .jaJP:
            return AppLocalization.t("日本語 (ja-JP)", "Japanese (ja-JP)")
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
            return AppLocalization.t("精简到30秒", "Shorten (30s)")
        case .personalExample:
            return AppLocalization.t("结合我经历举例", "Add Example")
        case .technicalDepth:
            return AppLocalization.t("补充核心细节", "More Depth")
        case .flipLanguage:
            return AppLocalization.t("中/英切换", "CN / EN")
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
    public var uiLanguage: UILanguage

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
        excludeFromScreenCapture: Bool = true,
        uiLanguage: UILanguage = .system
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
        self.uiLanguage = uiLanguage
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
        case uiLanguage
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
        self.uiLanguage = try container.decodeIfPresent(UILanguage.self, forKey: .uiLanguage) ?? defaults.uiLanguage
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
            return AppLocalization.t("未预热", "Idle")
        case .warmingUp:
            return AppLocalization.t("正在预热本地 Agent…", "Warming up local agent...")
        case .ready(let backendInfo):
            return AppLocalization.t("已就绪 · \(backendInfo)", "Ready · \(backendInfo)")
        case .streaming:
            return AppLocalization.t("正在生成口语提词…", "Generating spoken answer...")
        case .error(let message):
            return AppLocalization.t("错误: \(message)", "Error: \(message)")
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
