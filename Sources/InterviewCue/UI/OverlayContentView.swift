import AppKit
import SwiftUI

/// Translucent dark-glass macOS floating teleprompter HUD view.
public struct OverlayContentView: View {
    @ObservedObject var viewModel: AppViewModel

    private let bottomAnchorID = "teleprompter-bottom-anchor"
    private let scrollSpaceName = "teleprompter-scroll-space"

    /// Auto-follow state lives in an ObservableObject (the `@State` macro plugin is unavailable on CLT-only toolchains).
    private var scrollState: TeleprompterScrollState { viewModel.scrollState }
    private var lang: ResolvedUILanguage { viewModel.contextStore.settings.uiLanguage.resolved }

    private func L(_ zh: String, _ en: String) -> String {
        AppLocalization.t(zh, en, lang: lang)
    }

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let opacity = viewModel.contextStore.settings.overlayOpacity
        ZStack {
            VisualEffectBackgroundView(material: .hudWindow, blendingMode: .behindWindow, opacity: opacity)
            Color.black.opacity(max(0.24, opacity * 0.45))
                .allowsHitTesting(false)

            VStack(spacing: 8) {
                dragHandleBar
                topStatusBar
                audioCaptureStrip

                if let warning = activeWarningMessage {
                    warningBanner(warning)
                }

                teleprompterArea

                if viewModel.isShowingHistory {
                    historyDrawer
                }

                followUpAndUtilityBar
                quickAskBar
            }
            .padding(.top, 6)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                .allowsHitTesting(false)
        )
        .preferredColorScheme(.dark)
    }

    // MARK: - 1. Drag Handle & Top Status Bar

    private var dragHandleBar: some View {
        ZStack {
            WindowDragArea(showHandCursor: true)
            Capsule()
                .fill(Color.white.opacity(0.28))
                .frame(width: 40, height: 4)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 16)
        .help(L("按住此处或窗口空白处拖动位置", "Drag here or any empty area to move the window"))
    }

    private var topStatusBar: some View {
        HStack(spacing: 6) {
            agentStatusPill
            companyRoleBadge
            WindowDragArea(showHandCursor: true)
                .frame(minWidth: 16, maxWidth: .infinity, maxHeight: 24)
            asrCyclePill
            autoAnswerTogglePill
            captureProtectionButton
            fontControlButtons
            setupButton
            hideButton
        }
        .padding(.horizontal, 2)
        .frame(minHeight: 24)
    }

    private var agentStatusPill: some View {
        let badge = agentBadgePresentation
        return Button {
            if !viewModel.agentBridge.state.isBusy {
                viewModel.warmUpAgent()
            }
        } label: {
            Text(badge.label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(badge.foreground)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(badge.background, in: Capsule())
        }
        .buttonStyle(.plain)
        .help(viewModel.agentBridge.state.statusText)
    }

    private var companyRoleBadge: some View {
        let company = viewModel.contextStore.settings.companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let role = viewModel.contextStore.settings.roleTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = [company, role].filter { !$0.isEmpty }.joined(separator: " · ")
        let displayText = combined.isEmpty ? L("点击⚙️配置公司岗位", "Click ⚙️ to set role") : combined

        return Button {
            viewModel.openSetup()
        } label: {
            Text(displayText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(combined.isEmpty ? Color.white.opacity(0.55) : Color.white.opacity(0.88))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(L("打开面试背景与 Agent 配置", "Open interview context & agent settings"))
    }

    private var asrCyclePill: some View {
        Button {
            viewModel.cycleASRMode()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "captions.bubble")
                    .font(.system(size: 10))
                Text(asrPillLabel(for: viewModel.contextStore.settings.asrMode))
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.white.opacity(0.11), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(L("切换语音识别语言：\(viewModel.contextStore.settings.asrMode.displayName)", "Switch speech recognition language: \(viewModel.contextStore.settings.asrMode.displayName)"))
    }

    private var autoAnswerTogglePill: some View {
        let enabled = viewModel.contextStore.settings.autoAnswerOnPause
        return Button {
            viewModel.toggleAutoAnswerOnPause()
        } label: {
            Text(L("自动作答", "Auto"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(enabled ? Color.green.opacity(0.95) : Color.white.opacity(0.55))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    enabled ? Color.green.opacity(0.20) : Color.white.opacity(0.07),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .help(enabled
              ? L("已开启：考官停顿后自动出提词", "On: automatically answer when interviewer pauses")
              : L("已关闭：需手动点击「立即回答」或按 ⌘⇧↩", "Off: click \"Answer\" or press ⌘⇧↩ manually"))
    }

    private var captureProtectionButton: some View {
        let protected = viewModel.contextStore.settings.excludeFromScreenCapture
        return Button {
            viewModel.toggleExcludeFromScreenCapture()
        } label: {
            Image(systemName: protected ? "eye.slash.fill" : "eye")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(protected ? Color.cyan.opacity(0.95) : Color.white.opacity(0.5))
                .frame(width: 22, height: 22)
                .background(
                    protected ? Color.cyan.opacity(0.18) : Color.white.opacity(0.08),
                    in: Circle()
                )
        }
        .buttonStyle(.plain)
        .help(protected
              ? L("防录屏保护已开启：系统录屏/屏幕共享无法捕获本窗口（点击可切换）", "Screen-capture hiding ON: hidden from standard screen share/recording (click to toggle)")
              : L("防录屏保护已关闭：当前窗口可被录屏捕获（点击开启保护）", "Screen-capture hiding OFF: window is visible to screen capture (click to enable)"))
    }

    private var fontControlButtons: some View {
        HStack(spacing: 2) {
            Button {
                viewModel.adjustFontSize(delta: -1.5)
            } label: {
                Text("A-")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help(L("缩小提词字体", "Decrease font size"))

            Button {
                viewModel.adjustFontSize(delta: 1.5)
            } label: {
                Text("A+")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help(L("放大提词字体", "Increase font size"))
        }
    }

    private var setupButton: some View {
        Button {
            viewModel.openSetup()
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.82))
                .frame(width: 22, height: 22)
                .background(Color.white.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
        .help(L("配置公司岗位、个人简历与本地 Agent", "Configure company, role, resume & local agent"))
    }

    private var hideButton: some View {
        Button {
            viewModel.toggleOverlayVisibility()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 22, height: 22)
                .background(Color.white.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
        .help(L("隐藏悬浮窗 (⌥Space)", "Hide overlay (⌥Space)"))
    }

    // MARK: - 2. Interviewer Audio Strip

    private var audioCaptureStrip: some View {
        let listening = viewModel.audioService.isListening
        let level = max(0, min(1, CGFloat(viewModel.audioService.audioLevel)))
        let transcript = viewModel.audioService.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)

        return HStack(spacing: 8) {
            Button {
                viewModel.toggleListening()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: listening ? "waveform" : "waveform.and.mic")
                        .font(.system(size: 11, weight: .semibold))
                    Text(listening ? L("监听中", "Listening") : L("开始监听", "Listen"))
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    listening ? Color.red.opacity(0.72) : Color.blue.opacity(0.65),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .help(L("开始/暂停监听考官语音 (⌘⇧L)", "Start/pause listening (⌘⇧L)"))

            AudioLevelMeterView(level: level, isListening: listening)
                .frame(width: 34, height: 14)

            Text(transcript.isEmpty ? L("等待考官提问… (⌥Space 显隐 · ⌘⇧L 监听)", "Waiting for interviewer... (⌥Space hide · ⌘⇧L listen)") : transcript)
                .font(.system(size: 11.5))
                .foregroundStyle(transcript.isEmpty ? Color.white.opacity(0.45) : Color.white.opacity(0.88))
                .lineLimit(2)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)

            if viewModel.agentBridge.state == .streaming {
                Button {
                    viewModel.cancelCurrentGeneration()
                } label: {
                    Text(L("停止", "Stop"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.65), in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    viewModel.triggerImmediateAnswerFromLiveTranscript()
                } label: {
                    Text(L("立即回答 ⌘⏎", "Answer ⌘⏎"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.95))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(L("立即针对当前语音/文本生成口语提词 (⌘⇧Return)", "Generate spoken answer from live speech/input now (⌘⇧Return)"))
            }

            Button {
                viewModel.audioService.clearTranscript()
            } label: {
                Text(L("清空", "Clear"))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.72))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func warningBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.yellow)
                    .padding(.top, 1)
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.yellow.opacity(0.95))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    viewModel.dismissError()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
            }

            if viewModel.audioService.needsScreenCapturePermission {
                HStack(spacing: 8) {
                    Button {
                        viewModel.audioService.openScreenCaptureSettings()
                    } label: {
                        Label(L("打开权限设置", "Open Settings"), systemImage: "gearshape")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        viewModel.audioService.resetStaleScreenCaptureTCCAndRelaunch()
                    } label: {
                        Label(L("清理旧授权并重启", "Reset Permission & Relaunch"), systemImage: "arrow.clockwise.circle.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.yellow.opacity(0.92), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.red.opacity(0.22), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - 3. Spoken Teleprompter Area

    private var teleprompterArea: some View {
        GeometryReader { outer in
            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            Color.clear
                                .frame(height: 0)
                                .background(
                                    GeometryReader { geo in
                                        Color.clear.preference(
                                            key: TeleprompterTopOffsetKey.self,
                                            value: geo.frame(in: .named(scrollSpaceName)).minY
                                        )
                                    }
                                )

                            if viewModel.feed.isEmpty {
                                emptyTeleprompterPlaceholder
                            } else {
                                ForEach(viewModel.feed) { entry in
                                    teleprompterCard(entry, isLatest: entry.id == viewModel.feed.last?.id)
                                        .id(entry.id)
                                }
                            }

                            Color.clear
                                .frame(height: 1)
                                .id(bottomAnchorID)
                                .background(
                                    GeometryReader { geo in
                                        Color.clear.preference(
                                            key: TeleprompterBottomOffsetKey.self,
                                            value: geo.frame(in: .named(scrollSpaceName)).maxY
                                        )
                                    }
                                )
                        }
                        .padding(10)
                    }
                    .coordinateSpace(name: scrollSpaceName)
                    .onPreferenceChange(TeleprompterBottomOffsetKey.self) { bottomMaxY in
                        let distance = bottomMaxY - outer.size.height
                        scrollState.lastBottomDistance = distance
                        if distance < 48 && !scrollState.autoFollow {
                            scrollState.autoFollow = true
                        }
                    }
                    .onPreferenceChange(TeleprompterTopOffsetKey.self) { topMinY in
                        // Content moving down while not at bottom == the user scrolled up to re-read.
                        if topMinY > scrollState.lastContentTop + 2,
                           scrollState.lastBottomDistance >= 48,
                           scrollState.autoFollow {
                            scrollState.autoFollow = false
                        }
                        scrollState.lastContentTop = topMinY
                    }
                    .onChange(of: viewModel.feedRevision) { _, _ in
                        guard scrollState.autoFollow else { return }
                        proxy.scrollTo(bottomAnchorID, anchor: .bottom)
                    }

                    if !scrollState.autoFollow && !viewModel.feed.isEmpty {
                        Button {
                            scrollState.autoFollow = true
                            withAnimation(.easeOut(duration: 0.18)) {
                                proxy.scrollTo(bottomAnchorID, anchor: .bottom)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 10, weight: .bold))
                                Text(viewModel.isGenerating
                                     ? L("回到最新回答（生成中）", "Jump to Latest (Streaming)")
                                     : L("回到最新回答", "Jump to Latest"))
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.accentColor.opacity(0.85), in: Capsule())
                            .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                        }
                        .buttonStyle(.plain)
                        .padding(10)
                    }
                }
            }
        }
        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func teleprompterCard(_ entry: TeleprompterEntry, isLatest: Bool) -> some View {
        let answerOpacity = isLatest ? 0.96 : 0.74

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Text(L("考官", "Interviewer"))
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                Text(entry.question)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(isLatest ? 0.82 : 0.6))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                entryStatusBadge(entry)
            }

            switch entry.status {
            case .queued:
                Text(L("排队中：上一题答完后自动回答（期间考官的补充会合并到这一题）", "Queued: will answer automatically after the current one finishes (interjections merge here)"))
                    .font(.system(size: 12))
                    .italic()
                    .foregroundStyle(Color.orange.opacity(0.85))
            case .streaming where entry.answer.isEmpty:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L("正在生成自然口语回答…", "Drafting natural spoken answer..."))
                        .font(.system(size: 14))
                        .foregroundStyle(Color.white.opacity(0.72))
                }
            default:
                if !entry.answer.isEmpty {
                    Text(entry.answer)
                        .font(.system(size: viewModel.contextStore.settings.answerFontSize, weight: .regular))
                        .lineSpacing(6)
                        .foregroundStyle(Color.white.opacity(answerOpacity))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if case .failed(let message) = entry.status {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.red.opacity(0.9))
                        .lineLimit(3)
                }
            }

            if !entry.answer.isEmpty && entry.status != .streaming {
                HStack(spacing: 6) {
                    Spacer()
                    let timingParts: [String] = [
                        entry.firstTokenDisplay.isEmpty ? "" : L("首字 \(entry.firstTokenDisplay)", "TTFT \(entry.firstTokenDisplay)"),
                        entry.latencyDisplay.isEmpty ? "" : L("全文 \(entry.latencyDisplay)", "Total \(entry.latencyDisplay)"),
                        entry.backendBadge
                    ].filter { !$0.isEmpty }
                    let meta = timingParts.joined(separator: " · ")
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.45))
                    }
                    Button {
                        viewModel.copyAnswer(of: entry.id)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.6))
                            .padding(4)
                            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .help(L("复制这条参考答案", "Copy this answer"))
                }
            }
        }
        .padding(10)
        .background(
            Color.white.opacity(isLatest ? 0.075 : 0.035),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isLatest ? Color.cyan.opacity(0.32) : Color.clear, lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    @ViewBuilder
    private func entryStatusBadge(_ entry: TeleprompterEntry) -> some View {
        switch entry.status {
        case .queued:
            statusChip(L("排队中", "Queued"), color: .orange)
        case .streaming:
            statusChip(L("生成中", "Streaming"), color: .cyan)
        case .interrupted:
            statusChip(L("已中断", "Stopped"), color: .gray)
        case .failed:
            statusChip(L("失败", "Failed"), color: .red)
        case .done:
            Text(Self.timeFormatter.string(from: entry.timestamp))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.white.opacity(0.38))
        }
    }

    private func statusChip(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color.opacity(0.95))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private var emptyTeleprompterPlaceholder: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("InterviewCue 口语提词就绪", "InterviewCue Ready"))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))

            Text(L(
                "• 点击「开始监听」或按 ⌘⇧L 捕获考官语音，停顿后自动按同语种生成口语化回答。\n• 也可直接在下方输入框提问（中/英/粤/日自动同语种口语回复）。\n• 随时按 ⌥Space 隐藏或呼出本悬浮窗。",
                "• Click \"Listen\" or press ⌘⇧L to capture interviewer audio and auto-answer after pauses.\n• Or type/paste a question below (answers match the interviewer's language automatically).\n• Press ⌥Space anytime to hide or show this window."
            ))
                .font(.system(size: 12.5))
                .lineSpacing(4)
                .foregroundStyle(.white.opacity(0.58))

            if viewModel.contextStore.settings.companyName.isEmpty && viewModel.contextStore.settings.candidateSummary.isEmpty {
                Button {
                    viewModel.openSetup()
                } label: {
                    Label(L("去配置公司岗位与个人简历", "Set up Company, Role & Resume"), systemImage: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.accentColor.opacity(0.75), in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WindowDragArea(showHandCursor: false))
    }

    // MARK: - 4. Follow-ups, Copy & Collapsible History

    private var followUpAndUtilityBar: some View {
        let canFollowUp = viewModel.canFollowUp

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(QuickFollowUpKind.allCases) { kind in
                    Button {
                        viewModel.triggerFollowUp(kind)
                    } label: {
                        Text(kind.displayName)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(canFollowUp ? Color.white.opacity(0.9) : Color.white.opacity(0.38))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(canFollowUp ? 0.11 : 0.05), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canFollowUp)
                }

                Button {
                    viewModel.copyCurrentAnswer()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: viewModel.copiedFeedback ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10))
                        Text(viewModel.copiedFeedback ? L("已复制", "Copied") : L("复制", "Copy"))
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(viewModel.currentAnswer.isEmpty ? 0.38 : 0.9))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.currentAnswer.isEmpty)

                Button {
                    viewModel.clearFeed()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "trash")
                            .font(.system(size: 10))
                        Text(L("清空提词", "Clear Feed"))
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(viewModel.feed.isEmpty ? 0.38 : 0.85))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.feed.isEmpty)
                .help(L("清空已完成的提词卡片（问答历史仍保留）", "Clear finished cards from feed (saved history stays intact)"))

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        viewModel.isShowingHistory.toggle()
                    }
                } label: {
                    Text(L("历史 (\(viewModel.contextStore.history.count))", "History (\(viewModel.contextStore.history.count))"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(viewModel.isShowingHistory ? Color.accentColor : Color.white.opacity(0.88))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            viewModel.isShowingHistory ? Color.accentColor.opacity(0.22) : Color.white.opacity(0.10),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var historyDrawer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("最近问答记录", "Recent Q&A History"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                if !viewModel.contextStore.history.isEmpty {
                    Button(L("清空历史", "Clear History")) {
                        viewModel.contextStore.clearHistory()
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(.red.opacity(0.85))
                    .buttonStyle(.plain)
                }
            }

            if viewModel.contextStore.history.isEmpty {
                Text(L("暂无问答历史", "No saved Q&A history yet"))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(viewModel.contextStore.history.reversed())) { item in
                            Button {
                                viewModel.loadHistoryExchange(item)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.question)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.9))
                                        .lineLimit(1)
                                    Text(item.answer)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.white.opacity(0.55))
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 110)
            }
        }
        .padding(8)
        .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - 5. Bottom Quick Ask Bar

    private var quickAskBar: some View {
        HStack(spacing: 8) {
            TextField(
                L("输入或粘贴考官问题，中/英提问自动同语种口语回答...", "Type or paste a question (auto-matches interviewer language)..."),
                text: $viewModel.manualQuestionInput
            )
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(.white)
            .onSubmit {
                viewModel.submitManualQuestion()
            }

            Button {
                viewModel.submitManualQuestion()
            } label: {
                Text("⏎")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        viewModel.manualQuestionInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? Color.white.opacity(0.12)
                        : Color.accentColor.opacity(0.85),
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .disabled(viewModel.manualQuestionInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Helpers

    private var activeWarningMessage: String? {
        if let audioErr = viewModel.audioService.errorMessage,
           !audioErr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return audioErr
        }
        if let vmErr = viewModel.lastErrorMessage,
           !vmErr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return vmErr
        }
        return nil
    }

    private var teleprompterMetadataBadge: String? {
        if viewModel.agentBridge.state == .streaming {
            return "\(L("生成中", "Streaming")) · \(viewModel.contextStore.settings.backend.rawValue)"
        }
        let parts = [viewModel.lastLatencyDisplay, viewModel.lastBackendBadge].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var agentBadgePresentation: (label: String, foreground: Color, background: Color) {
        switch viewModel.agentBridge.state {
        case .ready:
            return (L("🟢 就绪", "🟢 Ready"), .green.opacity(0.95), Color.green.opacity(0.16))
        case .warmingUp:
            return (L("🟡 预热中", "🟡 Warming"), .yellow.opacity(0.95), Color.yellow.opacity(0.16))
        case .streaming:
            return (L("🔵 生成中", "🔵 Writing"), .cyan.opacity(0.95), Color.blue.opacity(0.22))
        case .error:
            return (L("🔴 错误", "🔴 Error"), .red.opacity(0.95), Color.red.opacity(0.20))
        case .idle:
            return (L("⚪ 未预热", "⚪ Idle"), .white.opacity(0.75), Color.white.opacity(0.10))
        }
    }

    private func asrPillLabel(for mode: ASRMode) -> String {
        switch mode {
        case .zhCN:
            return "中/EN"
        case .enUS:
            return "EN"
        case .zhHK:
            return "粤/EN"
        case .jaJP:
            return "日本語"
        }
    }
}

/// Scroll metrics used to pause auto-follow when the user scrolls up.
private struct TeleprompterTopOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct TeleprompterBottomOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Compact animated 4-bar audio meter driven by live RMS audio level.
private struct AudioLevelMeterView: View {
    let level: CGFloat
    let isListening: Bool

    private let multipliers: [CGFloat] = [0.45, 0.85, 1.0, 0.65]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<multipliers.count, id: \.self) { index in
                let barFraction = isListening ? max(0.16, min(1.0, level * multipliers[index] * 1.45)) : 0.16
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(isListening ? Color.green.opacity(0.9) : Color.white.opacity(0.25))
                    .frame(width: 4, height: 12 * barFraction)
                    .animation(.easeOut(duration: 0.08), value: level)
            }
        }
        .frame(height: 14, alignment: .center)
    }
}

/// NSVisualEffectView subclass that enables immediate first-click window dragging.
private final class DraggableVisualEffectView: NSVisualEffectView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

/// Transparent AppKit view that initiates window dragging on first mouse down.
private final class DraggableHostView: NSView {
    var showHandCursor: Bool

    init(showHandCursor: Bool) {
        self.showHandCursor = showHandCursor
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool {
        true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if showHandCursor {
            addCursorRect(bounds, cursor: .openHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

/// SwiftUI wrapper for a native macOS draggable window surface.
private struct WindowDragArea: NSViewRepresentable {
    let showHandCursor: Bool

    func makeNSView(context: Context) -> DraggableHostView {
        DraggableHostView(showHandCursor: showHandCursor)
    }

    func updateNSView(_ nsView: DraggableHostView, context: Context) {
        if nsView.showHandCursor != showHandCursor {
            nsView.showHandCursor = showHandCursor
            nsView.window?.invalidateCursorRects(for: nsView)
        }
    }
}

/// NSVisualEffectView wrapper providing native macOS dark-glass translucency.
private struct VisualEffectBackgroundView: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    let opacity: Double

    func makeNSView(context: Context) -> DraggableVisualEffectView {
        let view = DraggableVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.alphaValue = CGFloat(min(1.0, max(0.65, opacity)))
        return view
    }

    func updateNSView(_ nsView: DraggableVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.alphaValue = CGFloat(min(1.0, max(0.65, opacity)))
    }
}
