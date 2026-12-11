import AppKit
import Combine
import Foundation

@MainActor
public final class TeleprompterScrollState: ObservableObject {
    /// Follow the newest answer; paused while the user scrolls up to re-read earlier answers.
    @Published public var autoFollow: Bool = true
    public var lastContentTop: CGFloat = 0
    public var lastBottomDistance: CGFloat = 0

    public init() {}
}

@MainActor
public final class AppViewModel: ObservableObject {
    public let contextStore: ContextStore
    public let agentBridge: AgentBridge
    public let audioService: AudioTranscriptionService
    public let hotkeyManager: HotkeyManager
    public let scrollState = TeleprompterScrollState()

    @Published public var isOverlayVisible: Bool = true
    @Published public var manualQuestionInput: String = ""
    @Published public var activeQuestion: String = ""
    @Published public var currentAnswer: String = ""
    @Published public var lastBackendBadge: String = ""
    @Published public var lastLatencyDisplay: String = ""
    @Published public var isShowingHistory: Bool = false
    @Published public var lastErrorMessage: String? = nil
    @Published public var copiedFeedback: Bool = false
    @Published public var setupImportNotice: String? = nil
    @Published public var setupImportError: String? = nil

    /// Scrolling teleprompter feed: every question keeps its own reference answer card.
    @Published public private(set) var feed: [TeleprompterEntry] = []
    /// Incremented on every feed mutation so the UI can auto-scroll.
    @Published public private(set) var feedRevision: Int = 0
    @Published public private(set) var streamingEntryID: UUID? = nil

    private static let maxFeedEntries = 60

    public var isGenerating: Bool { streamingEntryID != nil }

    public var canFollowUp: Bool {
        !isGenerating && feed.last(where: { $0.status == .done && !$0.answer.isEmpty }) != nil
    }

    public var onOverlayVisibilityChanged: ((Bool) -> Void)?
    public var onOpenSetupRequested: (() -> Void)?
    public var onListeningStateChanged: ((Bool) -> Void)?
    public var onScreenCaptureExclusionChanged: ((Bool) -> Void)?
    public var onUILanguageChanged: ((UILanguage) -> Void)?

    private var cancellables = Set<AnyCancellable>()
    private var activeGenerationTask: Task<Void, Never>?
    private var copiedResetTask: Task<Void, Never>?
    private var generationCounter: UInt64 = 0

    public convenience init() {
        self.init(
            contextStore: ContextStore(),
            agentBridge: AgentBridge(),
            audioService: AudioTranscriptionService(),
            hotkeyManager: HotkeyManager()
        )
    }

    public init(
        contextStore: ContextStore,
        agentBridge: AgentBridge,
        audioService: AudioTranscriptionService,
        hotkeyManager: HotkeyManager
    ) {
        self.contextStore = contextStore
        self.agentBridge = agentBridge
        self.audioService = audioService
        self.hotkeyManager = hotkeyManager

        bindNestedPublishers()
        wireCallbacks()
        agentBridge.refreshDetectedCLIs()
    }

    // MARK: - Questions & Follow-ups

    /// Submits an interviewer question (spoken or typed).
    /// - If a question just started generating (< 4s) and has no output yet, merge the continuation into it.
    /// - Otherwise if an answer is still streaming, queue the new question (merging consecutive interjections).
    public func submitQuestion(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let id = streamingEntryID,
           let idx = feed.firstIndex(where: { $0.id == id }),
           feed[idx].answer.isEmpty,
           Date().timeIntervalSince(feed[idx].timestamp) < 4.0 {
            generationCounter &+= 1
            activeGenerationTask?.cancel()
            activeGenerationTask = nil
            agentBridge.cancelCurrentGeneration()
            let merged = feed[idx].question + " " + trimmed
            feed[idx].question = merged
            bumpFeed()
            startQuestionGeneration(entryID: id, question: merged)
            return
        }

        if isGenerating {
            enqueueQuestion(trimmed)
            return
        }

        let entry = TeleprompterEntry(question: trimmed, status: .streaming)
        appendEntry(entry)
        startQuestionGeneration(entryID: entry.id, question: trimmed)
    }

    private func enqueueQuestion(_ text: String) {
        if let lastIndex = feed.indices.last, feed[lastIndex].status == .queued {
            feed[lastIndex].question += " " + text
            bumpFeed()
        } else {
            appendEntry(TeleprompterEntry(question: text, status: .queued))
        }
    }

    private func startQuestionGeneration(entryID: UUID, question: String) {
        let recentHistory = Array(contextStore.history.suffix(6))
        let settings = contextStore.settings

        runGeneration(entryID: entryID) { [weak self] onDelta in
            guard let self else {
                throw CancellationError()
            }
            return try await self.agentBridge.askQuestion(
                question,
                settings: settings,
                recentHistory: recentHistory,
                onDelta: onDelta
            )
        }
    }

    private func processNextQueuedEntry() {
        guard !isGenerating,
              let next = feed.first(where: { $0.status == .queued }) else { return }
        startQuestionGeneration(entryID: next.id, question: next.question)
    }

    /// Submits text currently entered in the bottom quick-ask input box.
    public func submitManualQuestion() {
        let trimmed = manualQuestionInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        manualQuestionInput = ""
        submitQuestion(trimmed)
    }

    /// Immediately flushes live interviewer speech (or falls back to typed input) and requests an answer.
    public func triggerImmediateAnswerFromLiveTranscript() {
        let flushed = audioService.flushCurrentTranscript().trimmingCharacters(in: .whitespacesAndNewlines)
        if !flushed.isEmpty {
            submitQuestion(flushed)
            return
        }

        let manual = manualQuestionInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !manual.isEmpty {
            manualQuestionInput = ""
            submitQuestion(manual)
            return
        }
    }

    /// Triggers a one-tap follow-up refinement on the most recent completed answer card.
    public func triggerFollowUp(_ kind: QuickFollowUpKind) {
        guard !isGenerating,
              let latestDone = feed.last(where: { $0.status == .done && !$0.answer.isEmpty }) else { return }

        let targetExchange = QAExchange(
            question: latestDone.question,
            answer: latestDone.answer,
            latencyMs: nil,
            backendUsed: latestDone.backendBadge.isEmpty ? contextStore.settings.backend.rawValue : latestDone.backendBadge
        )

        let settings = contextStore.settings
        let entry = TeleprompterEntry(question: "\(latestDone.question) (\(kind.displayName))", status: .streaming)
        appendEntry(entry)

        runGeneration(entryID: entry.id) { [weak self] onDelta in
            guard let self else {
                throw CancellationError()
            }
            return try await self.agentBridge.askFollowUp(
                kind,
                lastExchange: targetExchange,
                settings: settings,
                onDelta: onDelta
            )
        }
    }

    /// Stops the active streaming answer (keeps its partial text in the feed) and continues any queued question.
    public func cancelCurrentGeneration() {
        generationCounter &+= 1
        activeGenerationTask?.cancel()
        activeGenerationTask = nil
        if let id = streamingEntryID {
            mutateEntry(id) { $0.status = .interrupted }
        }
        streamingEntryID = nil
        bumpFeed()
        agentBridge.cancelCurrentGeneration()
        processNextQueuedEntry()
    }

    /// Clears finished cards from the teleprompter feed (keeps any in-progress or queued question).
    public func clearFeed() {
        feed.removeAll { $0.status != .streaming && $0.status != .queued }
        bumpFeed()
    }

    /// Copies one specific card's answer.
    public func copyAnswer(of entryID: UUID) {
        guard let entry = feed.first(where: { $0.id == entryID }) else { return }
        copyToPasteboard(entry.answer)
    }

    // MARK: - Listening, Agent & UI Controls

    /// Toggles live interviewer speech capture and recognition.
    public func toggleListening() {
        if audioService.isListening {
            audioService.stopListening()
            return
        }

        lastErrorMessage = nil
        let settings = contextStore.settings
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.audioService.startListening(
                source: settings.audioSource,
                asrMode: settings.asrMode,
                autoAnswerOnPause: settings.autoAnswerOnPause,
                pauseThresholdSeconds: settings.pauseThresholdSeconds
            )
            if let audioErr = self.audioService.errorMessage, !audioErr.isEmpty {
                self.lastErrorMessage = audioErr
            }
        }
    }

    /// Saves current settings and warms up the configured local CLI/Ollama session.
    public func warmUpAgent() {
        contextStore.save()
        lastErrorMessage = nil
        let settings = contextStore.settings
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.agentBridge.warmUp(with: settings)
            if case .error(let message) = self.agentBridge.state {
                self.lastErrorMessage = message
            }
        }
    }

    /// Cycles the ASR language mode across Mandarin, English, Cantonese, and Japanese.
    public func cycleASRMode() {
        let modes = ASRMode.allCases
        guard let currentIndex = modes.firstIndex(of: contextStore.settings.asrMode) else {
            contextStore.settings.asrMode = .zhCN
            syncAudioConfigurationAndSave()
            return
        }
        let nextIndex = (currentIndex + 1) % modes.count
        contextStore.settings.asrMode = modes[nextIndex]
        syncAudioConfigurationAndSave()
    }

    /// Toggles automatic answering when the interviewer pauses speaking.
    public func toggleAutoAnswerOnPause() {
        contextStore.settings.autoAnswerOnPause.toggle()
        syncAudioConfigurationAndSave()
    }

    /// Synchronizes audio recognition configuration changes and persists settings.
    public func syncAudioConfigurationAndSave() {
        contextStore.save()
        let settings = contextStore.settings
        audioService.updateConfiguration(
            asrMode: settings.asrMode,
            autoAnswerOnPause: settings.autoAnswerOnPause,
            pauseThresholdSeconds: settings.pauseThresholdSeconds
        )
    }

    /// Adjusts teleprompter answer font size within a readable range.
    public func adjustFontSize(delta: Double) {
        let updated = contextStore.settings.answerFontSize + delta
        contextStore.settings.answerFontSize = min(28.0, max(13.0, updated))
        contextStore.save()
    }

    /// Toggles floating overlay visibility and notifies AppDelegate.
    public func toggleOverlayVisibility() {
        setOverlayVisible(!isOverlayVisible, notifyDelegate: true)
    }

    /// Updates overlay visibility state, optionally notifying AppDelegate to show/hide the panel.
    public func setOverlayVisible(_ visible: Bool, notifyDelegate: Bool = true) {
        isOverlayVisible = visible
        if notifyDelegate {
            onOverlayVisibilityChanged?(visible)
        }
    }

    /// Toggles macOS screen-capture and screen-share exclusion on app windows.
    public func toggleExcludeFromScreenCapture() {
        setExcludeFromScreenCapture(!contextStore.settings.excludeFromScreenCapture)
    }

    /// Updates screen-capture exclusion setting and notifies AppDelegate.
    public func setExcludeFromScreenCapture(_ exclude: Bool) {
        contextStore.settings.excludeFromScreenCapture = exclude
        contextStore.save()
        onScreenCaptureExclusionChanged?(exclude)
    }

    /// Updates UI language live across SwiftUI views, services, and macOS menus.
    public func setUILanguage(_ language: UILanguage) {
        contextStore.settings.uiLanguage = language
        AppLocalization.set(language)
        contextStore.save()
        onUILanguageChanged?(language)
    }

    /// Refreshes available models for the currently selected backend, optionally auto-selecting a detected model if the current one is stale.
    public func refreshModelsForCurrentBackend(force: Bool = false, autoSelectIfStale: Bool = false) {
        let backend = contextStore.settings.backend
        let customPath = contextStore.settings.customBinaryPath
        Task { @MainActor [weak self] in
            guard let self else { return }
            let models = await self.agentBridge.refreshModels(
                for: backend,
                customBinaryPath: customPath,
                force: force
            )
            guard autoSelectIfStale,
                  !models.isEmpty,
                  self.contextStore.settings.backend == backend else { return }
            let current = self.contextStore.settings.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
            let chosen = AgentBridge.chooseModel(for: backend, requested: current, available: models)
            if current.isEmpty || chosen.fallbackFrom != nil {
                self.contextStore.settings.modelName = chosen.model
                self.contextStore.save()
            }
        }
    }

    /// Requests opening the Setup window.
    public func openSetup() {
        onOpenSetupRequested?()
    }

    /// Copies the current answer to the macOS pasteboard with transient UI feedback.
    public func copyCurrentAnswer() {
        copyToPasteboard(currentAnswer)
    }

    private func copyToPasteboard(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)

        copiedFeedback = true
        copiedResetTask?.cancel()
        copiedResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.copiedFeedback = false
        }
    }

    /// Displays a previously saved Q&A exchange in the teleprompter area.
    public func loadHistoryExchange(_ exchange: QAExchange) {
        let entry = TeleprompterEntry(
            question: exchange.question,
            answer: exchange.answer,
            status: .done,
            backendBadge: exchange.backendUsed,
            firstTokenDisplay: Self.formatLatency(exchange.firstTokenMs),
            latencyDisplay: Self.formatLatency(exchange.latencyMs),
            timestamp: exchange.timestamp
        )
        if let queuedIndex = feed.firstIndex(where: { $0.status == .queued }) {
            feed.insert(entry, at: queuedIndex)
            bumpFeed()
        } else {
            appendEntry(entry)
        }
        isShowingHistory = false
    }

    /// Clears transient UI errors on both the view model and audio service.
    public func dismissError() {
        lastErrorMessage = nil
        audioService.clearError()
    }

    // MARK: - Private Helpers

    private func bindNestedPublishers() {
        forwardObjectWillChange(from: contextStore.objectWillChange)
        forwardObjectWillChange(from: agentBridge.objectWillChange)
        forwardObjectWillChange(from: audioService.objectWillChange)
        forwardObjectWillChange(from: scrollState.objectWillChange)

        audioService.$isListening
            .removeDuplicates()
            .sink { [weak self] listening in
                self?.onListeningStateChanged?(listening)
            }
            .store(in: &cancellables)

        agentBridge.$streamingAnswer
            .sink { [weak self] streamed in
                guard let self,
                      self.agentBridge.state == .streaming,
                      let id = self.streamingEntryID,
                      !streamed.isEmpty else { return }
                self.mutateEntry(id) { $0.answer = streamed }
            }
            .store(in: &cancellables)

        agentBridge.$modelFallbackNotice
            .compactMap { $0 }
            .sink { [weak self] notice in
                guard let self else { return }
                if let resolved = self.agentBridge.effectiveResolvedModel,
                   resolved.backend == self.contextStore.settings.backend,
                   !resolved.model.isEmpty,
                   self.contextStore.settings.modelName != resolved.model {
                    self.contextStore.settings.modelName = resolved.model
                    self.contextStore.save()
                } else if let resolved = self.agentBridge.effectiveAgyModel,
                          !resolved.isEmpty,
                          self.contextStore.settings.backend == .agy,
                          self.contextStore.settings.modelName != resolved {
                    self.contextStore.settings.modelName = resolved
                    self.contextStore.save()
                }
                self.lastErrorMessage = notice
            }
            .store(in: &cancellables)
    }

    private func forwardObjectWillChange<P: Publisher>(from publisher: P) where P.Failure == Never {
        publisher
            .sink { [weak self] _ in
                guard let self else { return }
                if Thread.isMainThread {
                    self.objectWillChange.send()
                } else {
                    Task { @MainActor [weak self] in
                        self?.objectWillChange.send()
                    }
                }
            }
            .store(in: &cancellables)
    }

    private func wireCallbacks() {
        audioService.onQuestionDetected = { [weak self] detectedQuestion in
            guard let self else { return }
            self.submitQuestion(detectedQuestion)
        }

        hotkeyManager.onToggleOverlay = { [weak self] in
            self?.toggleOverlayVisibility()
        }

        hotkeyManager.onTriggerAnswer = { [weak self] in
            self?.triggerImmediateAnswerFromLiveTranscript()
        }

        hotkeyManager.onToggleListening = { [weak self] in
            self?.toggleListening()
        }
    }

    /// Streams one answer into its own feed card. Generations are serialized: a new question never
    /// cancels the current one (cancelling would also kill the warm agy daemon and force a cold restart).
    private func runGeneration(
        entryID: UUID,
        operation: @escaping (@escaping (String) -> Void) async throws -> QAExchange
    ) {
        generationCounter &+= 1
        let currentGen = generationCounter

        streamingEntryID = entryID
        mutateEntry(entryID) {
            $0.status = .streaming
            $0.answer = ""
            $0.timestamp = Date()
        }
        lastErrorMessage = nil

        activeGenerationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let exchange = try await operation { [weak self] delta in
                    guard let self, self.generationCounter == currentGen else { return }
                    let bridgeStream = self.agentBridge.streamingAnswer
                    self.mutateEntry(entryID) { entry in
                        if !bridgeStream.isEmpty {
                            entry.answer = bridgeStream
                        } else {
                            entry.answer += delta
                        }
                    }
                }

                guard self.generationCounter == currentGen else { return }
                let firstToken = Self.formatLatency(exchange.firstTokenMs)
                let latency = Self.formatLatency(exchange.latencyMs)
                self.mutateEntry(entryID) {
                    $0.answer = exchange.answer
                    $0.status = .done
                    $0.backendBadge = exchange.backendUsed
                    $0.firstTokenDisplay = firstToken
                    $0.latencyDisplay = latency
                }
                self.lastBackendBadge = exchange.backendUsed
                self.lastLatencyDisplay = latency
                self.contextStore.appendExchange(exchange)
            } catch {
                guard self.generationCounter == currentGen else { return }
                if error is CancellationError || Task.isCancelled {
                    self.mutateEntry(entryID) { $0.status = .interrupted }
                } else {
                    let message = error.localizedDescription
                    self.mutateEntry(entryID) { $0.status = .failed(message) }
                    self.lastErrorMessage = message
                }
            }

            guard self.generationCounter == currentGen else { return }
            self.streamingEntryID = nil
            self.activeGenerationTask = nil
            self.bumpFeed()
            self.processNextQueuedEntry()
        }
    }

    // MARK: - Feed Helpers

    private func appendEntry(_ entry: TeleprompterEntry) {
        feed.append(entry)
        bumpFeed()
    }

    private func mutateEntry(_ id: UUID, _ mutate: (inout TeleprompterEntry) -> Void) {
        guard let index = feed.firstIndex(where: { $0.id == id }) else { return }
        mutate(&feed[index])
        bumpFeed()
    }

    private func bumpFeed() {
        if feed.count > Self.maxFeedEntries {
            var overflow = feed.count - Self.maxFeedEntries
            feed.removeAll { entry in
                guard overflow > 0, entry.status != .streaming, entry.status != .queued else { return false }
                overflow -= 1
                return true
            }
        }
        activeQuestion = feed.last?.question ?? ""
        currentAnswer = feed.last(where: { !$0.answer.isEmpty })?.answer ?? ""
        feedRevision &+= 1
    }

    private static func formatLatency(_ latencyMs: Int?) -> String {
        guard let latencyMs, latencyMs >= 0 else { return "" }
        if latencyMs < 1000 {
            return String(format: "%.2fs", Double(latencyMs) / 1000.0)
        }
        return String(format: "%.1fs", Double(latencyMs) / 1000.0)
    }
}
