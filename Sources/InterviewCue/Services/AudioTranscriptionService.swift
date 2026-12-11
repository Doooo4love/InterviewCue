import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import Speech

/// Non-actor audio capture bridge that receives `SCStream` audio callbacks and
/// `AVAudioEngine` microphone buffers on background queues, normalizes them to
/// 16 kHz mono Float32 PCM, computes perceptual RMS levels, and feeds the active
/// `SFSpeechAudioBufferRecognitionRequest`.
private final class AudioCapturePipeline: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private static let targetSampleRate: Double = 16_000
    private static let maxSystemRingSamples = 8_000
    private static let systemDrainThresholdSamples = 4_800
    private static let levelThrottleSeconds: CFAbsoluteTime = 0.05

    private let canonicalFormat: AVAudioFormat
    private let processingQueue = DispatchQueue(label: "com.interviewcue.audio.processing", qos: .userInteractive)
    private let stateLock = NSLock()

    private var activeSource: AudioSourceMode = .systemAudio
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var isStoppingStream = false

    private var systemConverter: AVAudioConverter?
    private var systemConverterSourceFormat: AVAudioFormat?
    private var micConverter: AVAudioConverter?
    private var micConverterSourceFormat: AVAudioFormat?

    private var systemSampleRing: [Float] = []
    private var smoothedLevel: Float = 0
    private var lastLevelDispatchTime: CFAbsoluteTime = 0

    var onAudioLevel: (@Sendable (Float) -> Void)?
    var onStreamError: (@Sendable (SCStream, Error) -> Void)?

    override init() {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            fatalError("Failed to create canonical 16kHz mono Float32 AVAudioFormat")
        }
        self.canonicalFormat = format
        super.init()
    }

    func configure(source: AudioSourceMode) {
        stateLock.lock()
        activeSource = source
        isStoppingStream = false
        stateLock.unlock()

        processingQueue.async { [weak self] in
            self?.systemSampleRing.removeAll(keepingCapacity: true)
            self?.systemConverter = nil
            self?.systemConverterSourceFormat = nil
            self?.micConverter = nil
            self?.micConverterSourceFormat = nil
            self?.smoothedLevel = 0
        }
    }

    func setRecognitionRequest(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        stateLock.lock()
        recognitionRequest = request
        stateLock.unlock()
    }

    func markStoppingStream(_ stopping: Bool) {
        stateLock.lock()
        isStoppingStream = stopping
        stateLock.unlock()
    }

    func reset() {
        stateLock.lock()
        recognitionRequest = nil
        isStoppingStream = true
        stateLock.unlock()

        processingQueue.async { [weak self] in
            self?.systemSampleRing.removeAll(keepingCapacity: false)
            self?.systemConverter = nil
            self?.systemConverterSourceFormat = nil
            self?.micConverter = nil
            self?.micConverterSourceFormat = nil
            self?.smoothedLevel = 0
        }
    }

    // MARK: - SCStreamOutput

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .audio else { return }
        guard CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer) else { return }
        guard let pcmBuffer = Self.makePCMBuffer(from: sampleBuffer) else { return }

        processingQueue.async { [weak self] in
            self?.handleSystemPCMBuffer(pcmBuffer)
        }
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        stateLock.lock()
        let stopping = isStoppingStream
        stateLock.unlock()
        guard !stopping else { return }
        onStreamError?(stream, error)
    }

    // MARK: - AVAudioEngine Microphone Tap

    func enqueueMicrophoneBuffer(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        guard let copied = Self.copyPCMBuffer(buffer) else { return }

        processingQueue.async { [weak self] in
            self?.handleMicrophonePCMBuffer(copied)
        }
    }

    // MARK: - Processing Queue

    private func handleSystemPCMBuffer(_ buffer: AVAudioPCMBuffer) {
        guard let canonical = convertToCanonical(
            buffer,
            converter: &systemConverter,
            cachedFormat: &systemConverterSourceFormat
        ) else { return }

        stateLock.lock()
        let source = activeSource
        stateLock.unlock()

        switch source {
        case .systemAudio:
            emitAudioBuffer(canonical)
        case .microphone:
            break
        case .both:
            appendToSystemRing(canonical)
            if systemSampleRing.count > Self.systemDrainThresholdSamples {
                let drainCount = systemSampleRing.count - (Self.systemDrainThresholdSamples / 2)
                if drainCount > 0, let drained = popSystemRingBuffer(count: drainCount) {
                    emitAudioBuffer(drained)
                }
            }
        }
    }

    private func handleMicrophonePCMBuffer(_ buffer: AVAudioPCMBuffer) {
        guard let canonical = convertToCanonical(
            buffer,
            converter: &micConverter,
            cachedFormat: &micConverterSourceFormat
        ) else { return }

        stateLock.lock()
        let source = activeSource
        stateLock.unlock()

        switch source {
        case .microphone:
            emitAudioBuffer(canonical)
        case .systemAudio:
            break
        case .both:
            let mixed = mixMicrophoneWithSystemRing(canonical)
            emitAudioBuffer(mixed)
        }
    }

    private func appendToSystemRing(_ buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }

        let samples = UnsafeBufferPointer(start: channelData, count: count)
        systemSampleRing.append(contentsOf: samples)
        if systemSampleRing.count > Self.maxSystemRingSamples {
            let overflow = systemSampleRing.count - Self.maxSystemRingSamples
            systemSampleRing.removeFirst(overflow)
        }
    }

    private func popSystemRingBuffer(count: Int) -> AVAudioPCMBuffer? {
        let take = min(count, systemSampleRing.count)
        guard take > 0 else { return nil }
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: canonicalFormat, frameCapacity: AVAudioFrameCount(take)),
              let dst = outBuffer.floatChannelData?[0] else { return nil }

        for i in 0..<take {
            dst[i] = systemSampleRing[i]
        }
        systemSampleRing.removeFirst(take)
        outBuffer.frameLength = AVAudioFrameCount(take)
        return outBuffer
    }

    private func mixMicrophoneWithSystemRing(_ micBuffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        let count = Int(micBuffer.frameLength)
        guard count > 0,
              !systemSampleRing.isEmpty,
              let micPtr = micBuffer.floatChannelData?[0] else {
            return micBuffer
        }

        let overlap = min(count, systemSampleRing.count)
        for i in 0..<overlap {
            let sum = micPtr[i] + systemSampleRing[i]
            micPtr[i] = min(1.0, max(-1.0, sum))
        }
        systemSampleRing.removeFirst(overlap)
        return micBuffer
    }

    private func emitAudioBuffer(_ canonicalBuffer: AVAudioPCMBuffer) {
        guard canonicalBuffer.frameLength > 0 else { return }

        updateSmoothedLevel(from: canonicalBuffer)

        stateLock.lock()
        let request = recognitionRequest
        stateLock.unlock()

        request?.append(canonicalBuffer)
    }

    private func updateSmoothedLevel(from canonicalBuffer: AVAudioPCMBuffer) {
        guard let samples = canonicalBuffer.floatChannelData?[0] else { return }
        let frameCount = Int(canonicalBuffer.frameLength)
        guard frameCount > 0 else { return }

        var sumSquares: Float = 0
        for i in 0..<frameCount {
            let s = samples[i]
            sumSquares += s * s
        }
        let rms = sqrt(sumSquares / Float(frameCount))
        // Convert RMS to perceptual 0...1 scale (-52 dB floor -> 0.0, -6 dB -> 1.0)
        let db = 20.0 * log10(max(rms, 1e-5))
        let normalized = min(1.0, max(0.0, (db + 52.0) / 46.0))
        smoothedLevel = smoothedLevel * 0.6 + normalized * 0.4

        let now = CFAbsoluteTimeGetCurrent()
        if now - lastLevelDispatchTime >= Self.levelThrottleSeconds {
            lastLevelDispatchTime = now
            onAudioLevel?(smoothedLevel)
        }
    }

    private func convertToCanonical(
        _ inputBuffer: AVAudioPCMBuffer,
        converter: inout AVAudioConverter?,
        cachedFormat: inout AVAudioFormat?
    ) -> AVAudioPCMBuffer? {
        let srcFormat = inputBuffer.format
        if srcFormat.sampleRate == canonicalFormat.sampleRate,
           srcFormat.channelCount == canonicalFormat.channelCount,
           srcFormat.commonFormat == .pcmFormatFloat32,
           !srcFormat.isInterleaved {
            return inputBuffer
        }

        if converter == nil || cachedFormat != srcFormat {
            converter = AVAudioConverter(from: srcFormat, to: canonicalFormat)
            cachedFormat = srcFormat
        }
        guard let activeConverter = converter else { return nil }

        let ratio = canonicalFormat.sampleRate / max(srcFormat.sampleRate, 1)
        let capacity = max(1, AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * ratio)) + 16)
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: canonicalFormat, frameCapacity: capacity) else {
            return nil
        }

        var didProvideInput = false
        var convertError: NSError?
        let status = activeConverter.convert(to: outputBuffer, error: &convertError) { _, outStatus in
            if didProvideInput {
                outStatus.pointee = .noDataNow
                return nil
            }
            didProvideInput = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        guard status != .error, convertError == nil, outputBuffer.frameLength > 0 else {
            return nil
        }
        return outputBuffer
    }

    // MARK: - CMSampleBuffer & AVAudioPCMBuffer Helpers

    private static func makePCMBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numSamples > 0 else { return nil }
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else {
            return nil
        }

        let asbd = asbdPointer.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM else { return nil }

        guard let srcFormat = makeAudioFormat(from: asbdPointer) else { return nil }

        var sizeNeeded = 0
        let probeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &sizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard (probeStatus == noErr || sizeNeeded > 0), sizeNeeded >= MemoryLayout<AudioBufferList>.size else {
            return nil
        }

        let rawABL = UnsafeMutableRawPointer.allocate(
            byteCount: sizeNeeded,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawABL.deallocate() }
        let ablPointer = rawABL.assumingMemoryBound(to: AudioBufferList.self)

        var retainedBlockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &sizeNeeded,
            bufferListOut: ablPointer,
            bufferListSize: sizeNeeded,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &retainedBlockBuffer
        )
        guard status == noErr else { return nil }

        let frameCount = AVAudioFrameCount(numSamples)
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: frameCount) else {
            return nil
        }
        pcmBuffer.frameLength = frameCount

        let srcBuffers = UnsafeMutableAudioBufferListPointer(ablPointer)
        let dstBuffers = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
        let bufferCount = min(srcBuffers.count, dstBuffers.count)
        for index in 0..<bufferCount {
            guard let srcData = srcBuffers[index].mData,
                  let dstData = dstBuffers[index].mData else { continue }
            let byteCount = min(Int(srcBuffers[index].mDataByteSize), Int(dstBuffers[index].mDataByteSize))
            if byteCount > 0 {
                memcpy(dstData, srcData, byteCount)
            }
        }
        return pcmBuffer
    }

    private static func makeAudioFormat(from asbdPointer: UnsafePointer<AudioStreamBasicDescription>) -> AVAudioFormat? {
        if let direct = AVAudioFormat(streamDescription: asbdPointer) {
            return direct
        }

        let asbd = asbdPointer.pointee
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isSignedInt = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0

        let commonFormat: AVAudioCommonFormat
        if isFloat && asbd.mBitsPerChannel == 32 {
            commonFormat = .pcmFormatFloat32
        } else if isSignedInt && asbd.mBitsPerChannel == 16 {
            commonFormat = .pcmFormatInt16
        } else if isSignedInt && asbd.mBitsPerChannel == 32 {
            commonFormat = .pcmFormatInt32
        } else {
            return nil
        }

        let channels = AVAudioChannelCount(max(1, asbd.mChannelsPerFrame))
        if channels <= 2 {
            return AVAudioFormat(
                commonFormat: commonFormat,
                sampleRate: asbd.mSampleRate,
                channels: channels,
                interleaved: !isNonInterleaved
            )
        }

        let tag = kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)
        guard let layout = AVAudioChannelLayout(layoutTag: tag) else { return nil }
        return AVAudioFormat(
            commonFormat: commonFormat,
            sampleRate: asbd.mSampleRate,
            interleaved: !isNonInterleaved,
            channelLayout: layout
        )
    }

    private static func copyPCMBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
            return nil
        }
        copy.frameLength = source.frameLength

        let srcList = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        let count = min(srcList.count, dstList.count)
        for index in 0..<count {
            guard let srcData = srcList[index].mData,
                  let dstData = dstList[index].mData else { continue }
            let byteCount = min(Int(srcList[index].mDataByteSize), Int(dstList[index].mDataByteSize))
            if byteCount > 0 {
                memcpy(dstData, srcData, byteCount)
            }
        }
        return copy
    }
}

/// Captures system audio (`ScreenCaptureKit`) and/or microphone (`AVAudioEngine`),
/// streams audio through Apple's `Speech` framework with seamless 50s rollover
/// and silence-pause debouncing for hands-free interview question detection.
@MainActor
public final class AudioTranscriptionService: ObservableObject {
    @Published public private(set) var isListening: Bool = false
    @Published public private(set) var liveTranscript: String = ""
    @Published public private(set) var audioLevel: Float = 0.0
    @Published public private(set) var permissionStatusText: String = AppLocalization.t("就绪", "Ready")
    @Published public private(set) var errorMessage: String? = nil
    @Published public private(set) var needsScreenCapturePermission: Bool = false

    public var onQuestionDetected: ((String) -> Void)?

    private static let rolloverSoftSeconds: Double = 45.0
    private static let rolloverHardSeconds: Double = 57.0
    private static let rolloverQuietWindowSeconds: Double = 0.8
    private static let rolloverPollSeconds: Double = 0.5

    private let pipeline = AudioCapturePipeline()
    private let screenCaptureQueue = DispatchQueue(label: "com.interviewcue.screencapture.audio", qos: .userInteractive)

    private var currentSource: AudioSourceMode = .systemAudio
    private var currentASRMode: ASRMode = .zhCN
    private var autoAnswerOnPause: Bool = true
    private var pauseThresholdSeconds: Double = 1.4

    private var listenSessionID: UInt64 = 0
    private var recognitionGeneration: UInt64 = 0
    private var debounceToken: UInt64 = 0

    private var scStream: SCStream?
    private var scReconnectTask: Task<Void, Never>?
    private var audioEngine: AVAudioEngine?
    private var micTapInstalled = false
    private var micConfigObserver: NSObjectProtocol?
    private var micRestartTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?

    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var recognitionTaskStartedAt: Date = Date()
    private var lastTextChangeAt: Date = Date()

    private var rolloverBufferedText: String = ""
    private var currentTaskText: String = ""
    private var committedPrefixInCurrentTask: String = ""

    private var silenceDebounceTask: Task<Void, Never>?
    private var rolloverTimerTask: Task<Void, Never>?
    private var restartBackoffTask: Task<Void, Never>?
    private var consecutiveRecognitionErrors = 0
    private var benignRestartTimestamps: [Date] = []

    public init() {
        pipeline.onAudioLevel = { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self, self.isListening else { return }
                self.audioLevel = level
            }
        }
        pipeline.onStreamError = { [weak self] stream, error in
            Task { @MainActor [weak self] in
                guard let self, self.isListening, self.scStream === stream else { return }
                let nsError = error as NSError
                if nsError.domain == SCStreamErrorDomain, nsError.code == SCStreamError.userDeclined.rawValue {
                    self.needsScreenCapturePermission = true
                    self.errorMessage = self.formatScreenCaptureError(error)
                    self.permissionStatusText = AppLocalization.t("系统录音权限已撤销", "Screen Recording revoked")
                    self.stopListening(preserveError: true)
                    return
                }
                self.errorMessage = AppLocalization.t(
                    "系统音频临时中断，正在自动重连…（\(error.localizedDescription)）",
                    "System audio interrupted; reconnecting... (\(error.localizedDescription))"
                )
                self.permissionStatusText = AppLocalization.t("系统音频重连中…", "Reconnecting system audio...")
                self.restartSystemAudioCapture(attempt: 0)
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isListening else { return }
                if self.currentSource == .systemAudio || self.currentSource == .both {
                    self.permissionStatusText = AppLocalization.t("系统唤醒，正在重连音频…", "System woke; reconnecting audio...")
                    self.restartSystemAudioCapture(attempt: 0)
                }
            }
        }
    }

    public func clearError() {
        errorMessage = nil
        needsScreenCapturePermission = false
    }

    public func startListening(
        source: AudioSourceMode,
        asrMode: ASRMode,
        autoAnswerOnPause: Bool,
        pauseThresholdSeconds: Double
    ) async {
        listenSessionID &+= 1
        let sessionID = listenSessionID

        tearDownCaptureAndRecognition(preserveError: false, preserveTranscript: false)

        self.currentSource = source
        self.currentASRMode = asrMode
        self.autoAnswerOnPause = autoAnswerOnPause
        self.pauseThresholdSeconds = Self.clampedPauseThreshold(pauseThresholdSeconds)
        self.errorMessage = nil
        self.needsScreenCapturePermission = false
        self.permissionStatusText = AppLocalization.t("正在检查权限…", "Checking permissions...")
        self.consecutiveRecognitionErrors = 0

        let speechAuthorized = await ensureSpeechAuthorization()
        guard listenSessionID == sessionID else { return }
        guard speechAuthorized else { return }

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: asrMode.rawValue)) else {
            permissionStatusText = AppLocalization.t("语音识别不可用", "Speech recognition unavailable")
            errorMessage = AppLocalization.t(
                "当前系统不支持 \(asrMode.displayName) 语音识别。",
                "Speech recognition for \(asrMode.displayName) is not supported on this Mac."
            )
            return
        }
        guard recognizer.isAvailable else {
            permissionStatusText = AppLocalization.t("语音识别暂不可用", "Speech recognition temporarily unavailable")
            errorMessage = AppLocalization.t(
                "语音识别服务当前不可用（\(asrMode.displayName)），请检查网络连接或「系统设置 -> 键盘 -> 听写」。",
                "Speech recognition is currently unavailable (\(asrMode.displayName)). Check your network or System Settings -> Keyboard -> Dictation."
            )
            return
        }
        self.speechRecognizer = recognizer

        if source == .microphone || source == .both {
            let micAuthorized = await ensureMicrophoneAuthorization()
            guard listenSessionID == sessionID else { return }
            guard micAuthorized else { return }
        }

        var shareableDisplay: SCDisplay?
        if source == .systemAudio || source == .both {
            if !CGPreflightScreenCaptureAccess() {
                _ = CGRequestScreenCaptureAccess()
            }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard listenSessionID == sessionID else { return }
                guard let mainDisplay = Self.preferredDisplay(from: content.displays) else {
                    needsScreenCapturePermission = true
                    permissionStatusText = AppLocalization.t("未找到显示器", "Display not found")
                    errorMessage = AppLocalization.t(
                        "未能获取主显示器用于系统音频采集，请检查「系统设置 -> 隐私与安全性 -> 录屏与系统录音」权限。",
                        "Could not access the main display for system audio capture. Check System Settings -> Privacy & Security -> Screen & System Audio Recording."
                    )
                    return
                }
                shareableDisplay = mainDisplay
            } catch {
                guard listenSessionID == sessionID else { return }
                needsScreenCapturePermission = true
                permissionStatusText = AppLocalization.t("系统录音权限未授权", "Screen Recording permission required")
                errorMessage = formatScreenCaptureError(error)
                return
            }
        }

        pipeline.configure(source: source)
        self.isListening = true
        startNewRecognitionTask()

        if source == .microphone || source == .both {
            do {
                try startMicrophoneCapture()
            } catch {
                errorMessage = AppLocalization.t(
                    "无法启动麦克风采集：\(error.localizedDescription)",
                    "Failed to start microphone capture: \(error.localizedDescription)"
                )
                permissionStatusText = AppLocalization.t("麦克风启动失败", "Microphone failed")
                stopListening(preserveError: true)
                return
            }
        }

        if let display = shareableDisplay, (source == .systemAudio || source == .both) {
            do {
                try await startSystemAudioCapture(on: display, sessionID: sessionID)
                guard listenSessionID == sessionID else { return }
            } catch {
                guard listenSessionID == sessionID else { return }
                needsScreenCapturePermission = true
                permissionStatusText = AppLocalization.t("系统录音启动失败", "System audio failed")
                errorMessage = formatScreenCaptureError(error)
                stopListening(preserveError: true)
                return
            }
        }

        guard listenSessionID == sessionID else { return }
        needsScreenCapturePermission = false
        permissionStatusText = AppLocalization.t("监听中（\(source.displayName)）", "Listening (\(source.displayName))")
    }

    public func stopListening() {
        listenSessionID &+= 1
        stopListening(preserveError: false)
    }

    public func updateConfiguration(
        asrMode: ASRMode,
        autoAnswerOnPause: Bool,
        pauseThresholdSeconds: Double
    ) {
        let previousASR = self.currentASRMode
        let previousAutoAnswer = self.autoAnswerOnPause
        let clampedPause = Self.clampedPauseThreshold(pauseThresholdSeconds)

        self.autoAnswerOnPause = autoAnswerOnPause
        self.pauseThresholdSeconds = clampedPause

        guard isListening else {
            self.currentASRMode = asrMode
            return
        }

        if previousASR != asrMode {
            guard let newRecognizer = SFSpeechRecognizer(locale: Locale(identifier: asrMode.rawValue)) else {
                errorMessage = "当前系统不支持 \(asrMode.displayName) 语音识别。"
                return
            }
            guard newRecognizer.isAvailable else {
                errorMessage = "语音识别服务当前不可用（\(asrMode.displayName)）。"
                return
            }
            self.currentASRMode = asrMode
            self.speechRecognizer = newRecognizer
            self.errorMessage = nil
            rotateRecognitionTask(carryUncommitted: true)
        }

        if !autoAnswerOnPause {
            cancelSilenceDebounceTimer()
        } else if !previousAutoAnswer && Self.isMeaningfulQuestionSegment(currentUncommittedText()) {
            resetSilenceDebounceTimer()
        }
    }

    public func flushCurrentTranscript() -> String {
        cancelSilenceDebounceTimer()
        let segment = currentUncommittedText().trimmingCharacters(in: .whitespacesAndNewlines)

        rolloverBufferedText = ""
        committedPrefixInCurrentTask = currentTaskText
        currentTaskText = ""
        liveTranscript = ""

        if isListening && !segment.isEmpty {
            rotateRecognitionTask(carryUncommitted: false)
        }
        return segment
    }

    public func clearTranscript() {
        cancelSilenceDebounceTimer()
        rolloverBufferedText = ""
        committedPrefixInCurrentTask = currentTaskText
        currentTaskText = ""
        liveTranscript = ""

        if isListening {
            rotateRecognitionTask(carryUncommitted: false)
        }
    }

    // MARK: - Private Stop & Teardown

    private func stopListening(preserveError: Bool) {
        tearDownCaptureAndRecognition(preserveError: preserveError, preserveTranscript: true)
        isListening = false
        audioLevel = 0.0
        if !preserveError {
            errorMessage = nil
            needsScreenCapturePermission = false
            permissionStatusText = AppLocalization.t("就绪", "Ready")
        }
    }

    private func tearDownCaptureAndRecognition(preserveError: Bool, preserveTranscript: Bool) {
        recognitionGeneration &+= 1
        cancelSilenceDebounceTimer()
        rolloverTimerTask?.cancel()
        rolloverTimerTask = nil
        restartBackoffTask?.cancel()
        restartBackoffTask = nil
        scReconnectTask?.cancel()
        scReconnectTask = nil
        micRestartTask?.cancel()
        micRestartTask = nil

        pipeline.reset()

        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil

        tearDownMicrophoneOnly()

        if let stream = scStream {
            scStream = nil
            pipeline.markStoppingStream(true)
            let capturePipeline = pipeline
            Task {
                try? stream.removeStreamOutput(capturePipeline, type: .audio)
                try? await stream.stopCapture()
            }
        }

        if !preserveTranscript {
            rolloverBufferedText = ""
            currentTaskText = ""
            committedPrefixInCurrentTask = ""
            liveTranscript = ""
        } else {
            // Preserve any un-flushed text across stop/restart if needed, without stale task prefix
            rolloverBufferedText = currentUncommittedText()
            currentTaskText = ""
            committedPrefixInCurrentTask = ""
        }

        if !preserveError {
            errorMessage = nil
            needsScreenCapturePermission = false
        }
    }

    // MARK: - Permissions

    public func openScreenCaptureSettings() {
        _ = CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    public func resetStaleScreenCaptureTCCAndRelaunch() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.local.interviewcue"
        let bundlePath = Bundle.main.bundlePath

        let resetProcess = Process()
        resetProcess.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        resetProcess.arguments = ["reset", "ScreenCapture", bundleID]
        try? resetProcess.run()
        resetProcess.waitUntilExit()

        _ = CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }

        if bundlePath.hasSuffix(".app") {
            let relaunch = Process()
            relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
            relaunch.arguments = ["-c", "sleep 0.6; open -n \"$1\"", "_", bundlePath]
            try? relaunch.run()
        }

        NSApplication.shared.terminate(nil)
    }

    private func ensureSpeechAuthorization() async -> Bool {
        let status = SFSpeechRecognizer.authorizationStatus()
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            let grantedStatus = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { authStatus in
                    continuation.resume(returning: authStatus)
                }
            }
            if grantedStatus == .authorized {
                return true
            }
            permissionStatusText = AppLocalization.t("语音识别权限未授权", "Speech Recognition not authorized")
            errorMessage = AppLocalization.t(
                "请在「系统设置 -> 隐私与安全性 -> 语音识别」中允许 InterviewCue 使用语音识别。",
                "Allow InterviewCue in System Settings -> Privacy & Security -> Speech Recognition."
            )
            return false
        case .denied, .restricted:
            permissionStatusText = AppLocalization.t("语音识别权限未授权", "Speech Recognition not authorized")
            errorMessage = AppLocalization.t(
                "请在「系统设置 -> 隐私与安全性 -> 语音识别」中允许 InterviewCue 使用语音识别。",
                "Allow InterviewCue in System Settings -> Privacy & Security -> Speech Recognition."
            )
            return false
        @unknown default:
            permissionStatusText = AppLocalization.t("语音识别权限未知", "Speech Recognition status unknown")
            errorMessage = AppLocalization.t(
                "无法确认语音识别权限状态，请在系统设置中检查。",
                "Could not verify Speech Recognition permission. Please check System Settings."
            )
            return false
        }
    }

    private func ensureMicrophoneAuthorization() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            if granted {
                return true
            }
            permissionStatusText = AppLocalization.t("麦克风权限未授权", "Microphone not authorized")
            errorMessage = AppLocalization.t(
                "请在「系统设置 -> 隐私与安全性 -> 麦克风」中允许 InterviewCue 访问麦克风。",
                "Allow InterviewCue in System Settings -> Privacy & Security -> Microphone."
            )
            return false
        case .denied, .restricted:
            permissionStatusText = AppLocalization.t("麦克风权限未授权", "Microphone not authorized")
            errorMessage = AppLocalization.t(
                "请在「系统设置 -> 隐私与安全性 -> 麦克风」中允许 InterviewCue 访问麦克风。",
                "Allow InterviewCue in System Settings -> Privacy & Security -> Microphone."
            )
            return false
        @unknown default:
            permissionStatusText = AppLocalization.t("麦克风权限未知", "Microphone status unknown")
            errorMessage = AppLocalization.t(
                "无法确认麦克风权限状态，请在系统设置中检查。",
                "Could not verify Microphone permission. Please check System Settings."
            )
            return false
        }
    }

    // MARK: - Capture Setup

    private func startSystemAudioCapture(on display: SCDisplay, sessionID: UInt64) async throws {
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 1
        // Minimal video frame configuration so SCStream initializes reliably without heavy video overhead
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        pipeline.markStoppingStream(false)
        let stream = SCStream(filter: filter, configuration: config, delegate: pipeline)
        try stream.addStreamOutput(pipeline, type: .audio, sampleHandlerQueue: screenCaptureQueue)
        self.scStream = stream

        do {
            try await stream.startCapture()
            if listenSessionID != sessionID {
                pipeline.markStoppingStream(true)
                try? stream.removeStreamOutput(pipeline, type: .audio)
                try? await stream.stopCapture()
                self.scStream = nil
            }
        } catch {
            pipeline.markStoppingStream(true)
            try? stream.removeStreamOutput(pipeline, type: .audio)
            self.scStream = nil
            throw error
        }
    }

    private func restartSystemAudioCapture(attempt: Int) {
        guard isListening, (currentSource == .systemAudio || currentSource == .both) else { return }
        let sessionID = listenSessionID

        if let oldStream = scStream {
            scStream = nil
            pipeline.markStoppingStream(true)
            let capturePipeline = pipeline
            Task {
                try? oldStream.removeStreamOutput(capturePipeline, type: .audio)
                try? await oldStream.stopCapture()
            }
        }

        let delays: [Double] = [0.5, 1.0, 2.0, 4.0, 8.0]
        let delay = delays[min(attempt, delays.count - 1)]

        scReconnectTask?.cancel()
        scReconnectTask = Task { @MainActor [weak self] in
            let nanos = UInt64(delay * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard let self, !Task.isCancelled, self.isListening, self.listenSessionID == sessionID else { return }

            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard !Task.isCancelled, self.isListening, self.listenSessionID == sessionID else { return }
                guard let display = Self.preferredDisplay(from: content.displays) else {
                    self.permissionStatusText = "系统音频重连中…"
                    self.restartSystemAudioCapture(attempt: attempt + 1)
                    return
                }
                try await self.startSystemAudioCapture(on: display, sessionID: sessionID)
                guard !Task.isCancelled, self.isListening, self.listenSessionID == sessionID else { return }
                self.errorMessage = nil
                self.needsScreenCapturePermission = false
                self.permissionStatusText = "监听中（\(self.currentSource.displayName)）"
            } catch {
                guard !Task.isCancelled, self.isListening, self.listenSessionID == sessionID else { return }
                let nsError = error as NSError
                if nsError.domain == SCStreamErrorDomain, nsError.code == SCStreamError.userDeclined.rawValue {
                    self.needsScreenCapturePermission = true
                    self.errorMessage = self.formatScreenCaptureError(error)
                    self.permissionStatusText = "系统录音权限未授权"
                    self.stopListening(preserveError: true)
                    return
                }
                self.permissionStatusText = "系统音频重连中…"
                self.restartSystemAudioCapture(attempt: attempt + 1)
            }
        }
    }

    private func tearDownMicrophoneOnly() {
        if let observer = micConfigObserver {
            NotificationCenter.default.removeObserver(observer)
            micConfigObserver = nil
        }
        if let engine = audioEngine {
            if micTapInstalled {
                engine.inputNode.removeTap(onBus: 0)
                micTapInstalled = false
            }
            if engine.isRunning {
                engine.stop()
            }
            audioEngine = nil
        }
    }

    private func startMicrophoneCapture() throws {
        tearDownMicrophoneOnly()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)

        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(
                domain: "com.interviewcue.audio",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "未检测到可用的麦克风输入设备。"]
            )
        }

        let capturePipeline = self.pipeline
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
            capturePipeline.enqueueMicrophoneBuffer(buffer)
        }
        micTapInstalled = true

        engine.prepare()
        do {
            try engine.start()
            self.audioEngine = engine
            self.micConfigObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engine,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleMicrophoneConfigurationChange()
                }
            }
        } catch {
            inputNode.removeTap(onBus: 0)
            micTapInstalled = false
            throw error
        }
    }

    private func handleMicrophoneConfigurationChange() {
        guard isListening, (currentSource == .microphone || currentSource == .both) else { return }
        let sessionID = listenSessionID
        tearDownMicrophoneOnly()

        micRestartTask?.cancel()
        micRestartTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var lastError: Error?
            for attempt in 0..<5 {
                if attempt > 0 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                guard !Task.isCancelled, self.isListening, self.listenSessionID == sessionID else { return }
                do {
                    try self.startMicrophoneCapture()
                    self.errorMessage = nil
                    return
                } catch {
                    lastError = error
                }
            }
            guard !Task.isCancelled, self.isListening, self.listenSessionID == sessionID else { return }
            let detail = lastError?.localizedDescription ?? "未知设备错误"
            self.errorMessage = "麦克风设备切换后重连失败（\(detail)），系统音频仍可继续使用。"
        }
    }

    private static func preferredDisplay(from displays: [SCDisplay]) -> SCDisplay? {
        let mainID = CGMainDisplayID()
        return displays.first(where: { $0.displayID == mainID }) ?? displays.first
    }

    // MARK: - Speech Recognition & Rollover

    private func startNewRecognitionTask() {
        guard isListening else { return }

        recognitionGeneration &+= 1
        let generation = recognitionGeneration

        restartBackoffTask?.cancel()
        restartBackoffTask = nil

        let previousRequest = recognitionRequest
        let previousTask = recognitionTask

        pipeline.setRecognitionRequest(nil)
        self.recognitionRequest = nil
        self.recognitionTask = nil

        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            previousRequest?.endAudio()
            previousTask?.cancel()
            permissionStatusText = "语音识别暂不可用，重试中…"
            scheduleRecognitionRestart(delaySeconds: 1.0)
            return
        }

        let newRequest = SFSpeechAudioBufferRecognitionRequest()
        newRequest.shouldReportPartialResults = true
        newRequest.taskHint = .dictation
        if #available(macOS 13.0, *) {
            newRequest.addsPunctuation = true
        }
        if recognizer.supportsOnDeviceRecognition {
            newRequest.requiresOnDeviceRecognition = true
        }

        // Swap active request on the pipeline before finishing the old task to avoid audio gaps
        self.recognitionRequest = newRequest
        pipeline.setRecognitionRequest(newRequest)

        previousRequest?.endAudio()
        previousTask?.cancel()

        currentTaskText = ""
        committedPrefixInCurrentTask = ""
        recognitionTaskStartedAt = Date()

        let task = recognizer.recognitionTask(with: newRequest) { [weak self] result, error in
            Task { @MainActor [weak self] in
                self?.handleRecognitionResult(result, error: error, generation: generation)
            }
        }
        self.recognitionTask = task

        scheduleRolloverTimer(for: generation)
    }

    private func rotateRecognitionTask(carryUncommitted: Bool) {
        guard isListening else { return }

        if carryUncommitted {
            rolloverBufferedText = currentUncommittedText()
        } else {
            rolloverBufferedText = ""
        }
        currentTaskText = ""
        committedPrefixInCurrentTask = ""

        startNewRecognitionTask()

        if carryUncommitted && autoAnswerOnPause && Self.isMeaningfulQuestionSegment(currentUncommittedText()) {
            resetSilenceDebounceTimer()
        }
    }

    private func scheduleRolloverTimer(for generation: UInt64) {
        rolloverTimerTask?.cancel()
        rolloverTimerTask = Task { [weak self] in
            let initialNanos = UInt64(Self.rolloverSoftSeconds * 1_000_000_000)
            try? await Task.sleep(nanoseconds: initialNanos)
            while !Task.isCancelled {
                let shouldRotate = await MainActor.run { [weak self] () -> Bool in
                    guard let self, self.isListening, self.recognitionGeneration == generation else {
                        return false
                    }
                    let taskElapsed = Date().timeIntervalSince(self.recognitionTaskStartedAt)
                    let quietDuration = Date().timeIntervalSince(self.lastTextChangeAt)
                    if quietDuration >= Self.rolloverQuietWindowSeconds || taskElapsed >= Self.rolloverHardSeconds {
                        self.rotateRecognitionTask(carryUncommitted: true)
                        return true
                    }
                    return false
                }
                if shouldRotate {
                    return
                }
                let stillActive = await MainActor.run { [weak self] in
                    guard let self else { return false }
                    return self.isListening && self.recognitionGeneration == generation
                }
                if !stillActive {
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(Self.rolloverPollSeconds * 1_000_000_000))
            }
        }
    }

    private func handleRecognitionResult(
        _ result: SFSpeechRecognitionResult?,
        error: Error?,
        generation: UInt64
    ) {
        guard isListening, generation == recognitionGeneration else { return }

        if let result {
            let newText = result.bestTranscription.formattedString
            let textChanged = (newText != currentTaskText)
            currentTaskText = newText

            let uncommitted = currentUncommittedText()
            if !uncommitted.isEmpty {
                liveTranscript = uncommitted
                consecutiveRecognitionErrors = 0
                errorMessage = nil
                if permissionStatusText != "监听中（\(currentSource.displayName)）" {
                    permissionStatusText = "监听中（\(currentSource.displayName)）"
                }
            }

            if textChanged {
                lastTextChangeAt = Date()
                if autoAnswerOnPause && Self.isMeaningfulQuestionSegment(uncommitted) {
                    resetSilenceDebounceTimer()
                } else {
                    cancelSilenceDebounceTimer()
                }
            }

            if result.isFinal {
                rotateRecognitionTask(carryUncommitted: true)
            }
            return
        }

        if let error {
            let nsError = error as NSError
            // Preserve buffered speech before restarting
            let preserved = currentUncommittedText()
            rolloverBufferedText = preserved
            currentTaskText = ""
            committedPrefixInCurrentTask = ""

            let shouldReArmDebounce = autoAnswerOnPause && Self.isMeaningfulQuestionSegment(preserved)

            // Benign timeout / no-speech / rollover termination codes restart seamlessly (with rate guard)
            let isBenignNoSpeech = (nsError.domain == "kAFAssistantErrorDomain" && [1110, 203, 216, 301].contains(nsError.code))
                || nsError.localizedDescription.localizedCaseInsensitiveContains("no speech")
            if isBenignNoSpeech {
                let now = Date()
                benignRestartTimestamps = benignRestartTimestamps.filter { now.timeIntervalSince($0) < 30.0 }
                benignRestartTimestamps.append(now)
                let delay = benignRestartTimestamps.count > 15 ? 1.0 : 0.15
                scheduleRecognitionRestart(delaySeconds: delay)
                if shouldReArmDebounce {
                    resetSilenceDebounceTimer()
                }
                return
            }

            consecutiveRecognitionErrors += 1
            let backoff = min(5.0, 0.35 * pow(2.0, Double(consecutiveRecognitionErrors - 1)))
            permissionStatusText = "语音识别重连中…"
            errorMessage = "语音识别临时异常，正在自动重连（\(error.localizedDescription)）"
            scheduleRecognitionRestart(delaySeconds: backoff)
            if shouldReArmDebounce {
                resetSilenceDebounceTimer()
            }
        }
    }

    private func scheduleRecognitionRestart(delaySeconds: Double) {
        guard isListening else { return }
        let currentGen = recognitionGeneration
        restartBackoffTask?.cancel()
        restartBackoffTask = Task { [weak self] in
            let nanos = UInt64(max(0.05, delaySeconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.isListening, self.recognitionGeneration == currentGen else { return }
                self.startNewRecognitionTask()
            }
        }
    }

    // MARK: - Silence Debounce

    private func resetSilenceDebounceTimer() {
        silenceDebounceTask?.cancel()
        debounceToken &+= 1
        let token = debounceToken
        let session = listenSessionID
        let delaySeconds = pauseThresholdSeconds

        silenceDebounceTask = Task { [weak self] in
            let nanos = UInt64(delaySeconds * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      self.isListening,
                      self.debounceToken == token,
                      self.listenSessionID == session else { return }
                self.commitOnSilencePause()
            }
        }
    }

    private func cancelSilenceDebounceTimer() {
        debounceToken &+= 1
        silenceDebounceTask?.cancel()
        silenceDebounceTask = nil
    }

    private func commitOnSilencePause() {
        guard isListening, autoAnswerOnPause else { return }

        let segment = currentUncommittedText().trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isMeaningfulQuestionSegment(segment) else {
            rolloverBufferedText = ""
            committedPrefixInCurrentTask = currentTaskText
            currentTaskText = ""
            liveTranscript = ""
            return
        }

        rolloverBufferedText = ""
        committedPrefixInCurrentTask = currentTaskText
        currentTaskText = ""
        liveTranscript = ""

        rotateRecognitionTask(carryUncommitted: false)
        onQuestionDetected?(segment)
    }

    // MARK: - Text & Formatting Helpers

    private func currentUncommittedText() -> String {
        let taskDelta: String
        if committedPrefixInCurrentTask.isEmpty {
            taskDelta = currentTaskText
        } else if currentTaskText.hasPrefix(committedPrefixInCurrentTask) {
            taskDelta = String(currentTaskText.dropFirst(committedPrefixInCurrentTask.count))
        } else {
            taskDelta = currentTaskText
        }
        return Self.joinTranscriptParts(rolloverBufferedText, taskDelta)
    }

    nonisolated public static func isMeaningfulQuestionSegment(_ text: String) -> Bool {
        let stripped = text.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
                && !CharacterSet.symbols.contains(scalar)
        }
        let cleaned = String(String.UnicodeScalarView(stripped))
        guard !cleaned.isEmpty else { return false }

        let cjkCount = cleaned.unicodeScalars.filter { scalar in
            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
        }.count

        let latinWords = text
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { word in
                !word.isEmpty && word.unicodeScalars.contains { ($0.value >= 97 && $0.value <= 122) || ($0.value >= 48 && $0.value <= 57) }
            }

        guard cjkCount >= 6 || latinWords.count >= 3 else {
            return false
        }

        // Check filler stop-list
        let englishFillers: Set<String> = [
            "ok", "okay", "right", "yeah", "yes", "uh", "um", "mm", "hmm", "sure"
        ]
        var remainingEnglish = latinWords
        // Strip "got it" bigrams
        var filteredEnglish: [String] = []
        var i = 0
        while i < remainingEnglish.count {
            if i + 1 < remainingEnglish.count && remainingEnglish[i] == "got" && remainingEnglish[i + 1] == "it" {
                i += 2
                continue
            }
            if !englishFillers.contains(remainingEnglish[i]) {
                filteredEnglish.append(remainingEnglish[i])
            }
            i += 1
        }
        remainingEnglish = filteredEnglish

        let cjkOnlyScalars = cleaned.unicodeScalars.filter { scalar in
            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
        }
        var remainingCJK = String(String.UnicodeScalarView(cjkOnlyScalars))
        let cjkFillers = ["嗯嗯", "好的", "对的", "是的", "嗯", "啊", "哦", "噢", "呃", "好", "对", "是"]
        for filler in cjkFillers {
            remainingCJK = remainingCJK.replacingOccurrences(of: filler, with: "")
        }

        return !remainingCJK.isEmpty || !remainingEnglish.isEmpty
    }

    private func formatScreenCaptureError(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain, nsError.code == SCStreamError.userDeclined.rawValue {
            return AppLocalization.t(
                "系统录音未生效：若「录屏与系统录音」里开关已是打开状态，说明旧版本临时签名导致权限失效，请点下方「清理旧授权并重启」后重新开启一次。",
                "System audio permission is not active. If the toggle in Screen & System Audio Recording already looks ON, a stale ad-hoc signature is blocking it — click \"Reset Permission & Relaunch\" below and enable it once."
            )
        }
        return AppLocalization.t(
            "无法采集系统音频：若已在系统设置中打开开关仍提示此错误，请点「清理旧授权并重启」（或在设置中点「-」移除后重新添加）。（\(error.localizedDescription)）",
            "Cannot capture system audio. If the switch is already ON in System Settings, click \"Reset Permission & Relaunch\" (or remove with \"-\" and re-add). (\(error.localizedDescription))"
        )
    }

    private static func clampedPauseThreshold(_ seconds: Double) -> Double {
        min(5.0, max(0.4, seconds))
    }

    private static func joinTranscriptParts(_ lhs: String, _ rhs: String) -> String {
        let left = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        if left.isEmpty { return right }
        if right.isEmpty { return left }

        if let lastScalar = left.unicodeScalars.last,
           let firstScalar = right.unicodeScalars.first,
           lastScalar.isASCII && firstScalar.isASCII {
            return "\(left) \(right)"
        }
        return "\(left)\(right)"
    }
}
