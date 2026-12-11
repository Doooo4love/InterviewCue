import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Three-tab macOS configuration window for Company/Role JD, Candidate Dossier, and Local Agent/Audio setup.
public struct SetupWindowView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var contextStore: ContextStore

    private var lang: ResolvedUILanguage { viewModel.contextStore.settings.uiLanguage.resolved }

    private func L(_ zh: String, _ en: String) -> String {
        AppLocalization.t(zh, en, lang: lang)
    }

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        self.contextStore = viewModel.contextStore
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(L("面试背景与本地 Agent 配置", "Interview Context & Local Agent Setup"))
                    .font(.headline)
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "globe")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: uiLanguageBinding) {
                        ForEach(UILanguage.allCases) { option in
                            Text(option.displayName(in: lang)).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 6)

            TabView {
                companyRoleTab
                    .tabItem {
                        Label(L("公司与岗位背景", "Company & Role"), systemImage: "building.2")
                    }

                personalBackgroundTab
                    .tabItem {
                        Label(L("个人详细背景", "Background & Resume"), systemImage: "person.text.rectangle")
                    }

                agentAndAudioTab
                    .tabItem {
                        Label(L("本地 Agent 与语音", "Agent & Audio"), systemImage: "cpu")
                    }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .frame(minWidth: 680, minHeight: 560)
        .onAppear {
            viewModel.agentBridge.refreshDetectedCLIs()
            viewModel.refreshModelsForCurrentBackend(force: false, autoSelectIfStale: false)
        }
        .onDisappear {
            viewModel.contextStore.save()
        }
    }

    // MARK: - Tab 1: Company & Role

    private var companyRoleTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L(
                "提前输入目标公司、岗位要求与面试轮次，Agent 预热后即可在回答中自然贴合业务场景。",
                "Enter the target company, role, and interview round ahead of time so the warmed-up agent tailors every spoken answer."
            ))
                .font(.callout)
                .foregroundStyle(.secondary)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text(L("公司名称", "Company"))
                        .frame(width: 104, alignment: .trailing)
                    TextField(L("例如：字节跳动 / Stripe / OpenAI", "e.g. Stripe / OpenAI / ByteDance"), text: $contextStore.settings.companyName)
                        .textFieldStyle(.roundedBorder)
                }

                GridRow {
                    Text(L("目标岗位", "Target Role"))
                        .frame(width: 104, alignment: .trailing)
                    TextField(L("例如：高级后端架构师 / iOS Engineer", "e.g. Staff Backend Engineer / iOS Engineer"), text: $contextStore.settings.roleTitle)
                        .textFieldStyle(.roundedBorder)
                }

                GridRow {
                    Text(L("面试轮次/备注", "Round / Notes"))
                        .frame(width: 104, alignment: .trailing)
                    TextField(L("例如：技术二面、系统设计、英文 Behavioral", "e.g. System Design, Hiring Manager Behavioral"), text: $contextStore.settings.interviewRoundNotes)
                        .textFieldStyle(.roundedBorder)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L("岗位描述 (JD / 核心考察点)", "Job Description / Key Focus Areas"))
                    .font(.subheadline.weight(.medium))
                TextEditor(text: $contextStore.settings.jobDescription)
                    .font(.body)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
            }

            HStack {
                statusIndicatorView
                Spacer()
                Button(L("仅保存", "Save")) {
                    viewModel.contextStore.save()
                }
                Button(L("保存并预热 Agent", "Save & Warm Up Agent")) {
                    viewModel.warmUpAgent()
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.agentBridge.state.isBusy)
            }
        }
        .padding(.top, 8)
    }

    // MARK: - Tab 2: Personal Background

    private var personalBackgroundTab: some View {
        let candidateCount = viewModel.contextStore.settings.candidateSummary.count
        let importedCount = viewModel.contextStore.settings.importedFilesSummary.count
        let totalCount = candidateCount + importedCount

        return VStack(alignment: .leading, spacing: 12) {
            Text(L(
                "填写个人经历、核心项目亮点与量化成果，或直接导入 PDF/Markdown 简历与项目笔记目录。",
                "Add your background, key projects, and measurable impact, or import PDF/Markdown resumes and local notes folders."
            ))
                .font(.callout)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L("个人详细背景 / 简历亮点", "Background & Resume Highlights"))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(L(
                        "个人输入 \(candidateCount) 字 · 导入文件 \(importedCount) 字 · 共 \(totalCount) 字符",
                        "Notes \(candidateCount) · Imported \(importedCount) · Total \(totalCount) chars"
                    ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                TextEditor(text: $contextStore.settings.candidateSummary)
                    .font(.body)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
                    .frame(minHeight: 150)
            }

            HStack(spacing: 8) {
                Button(L("导入简历文件 (.pdf/.md/.txt)", "Import Files (.pdf/.md/.txt)")) {
                    pickAndImportResumeFiles()
                }

                Button(L("绑定本地背景文件夹 (--add-dir)", "Bind Context Folder (--add-dir)")) {
                    pickAndScanBackgroundDirectory()
                }

                Button(L("清空导入内容", "Clear Imported"), role: .destructive) {
                    viewModel.contextStore.clearImportedFiles()
                    viewModel.setupImportNotice = L("已清空导入的文件与目录绑定。", "Cleared imported files and folder binding.")
                    viewModel.setupImportError = nil
                }
                .disabled(importedCount == 0 && viewModel.contextStore.settings.backgroundDirectoryPath.isEmpty)

                Spacer()
            }

            if !viewModel.contextStore.settings.backgroundDirectoryPath.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.secondary)
                    Text(L(
                        "已绑定目录：\(viewModel.contextStore.settings.backgroundDirectoryPath)",
                        "Bound folder: \(viewModel.contextStore.settings.backgroundDirectoryPath)"
                    ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if let importNotice = viewModel.setupImportNotice {
                Text(importNotice)
                    .font(.caption)
                    .foregroundStyle(.green)
            }

            if let importError = viewModel.setupImportError {
                Text(importError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if !viewModel.contextStore.settings.importedFilesSummary.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("已导入文档摘要预览", "Imported Document Preview"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    ScrollView {
                        Text(viewModel.contextStore.settings.importedFilesSummary)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(height: 92)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            HStack {
                statusIndicatorView
                Spacer()
                Button(L("保存并预热 Agent", "Save & Warm Up Agent")) {
                    viewModel.warmUpAgent()
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.agentBridge.state.isBusy)
            }
        }
        .padding(.top, 8)
    }

    // MARK: - Tab 3: Agent & Audio

    private var agentAndAudioTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                backendSection
                Divider()
                modelSection
                Divider()
                audioAndOverlaySection
                Divider()

                HStack {
                    statusIndicatorView
                    Spacer()
                    Button(L("保存设置", "Save Settings")) {
                        viewModel.syncAudioConfigurationAndSave()
                    }
                    Button(L("立即测试并预热 Agent", "Test & Warm Up Agent")) {
                        viewModel.warmUpAgent()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.agentBridge.state.isBusy)
                }
            }
            .padding(.top, 8)
            .padding(.trailing, 4)
        }
    }

    private var backendSection: some View {
        let selectedBackend = viewModel.contextStore.settings.backend
        let detectedPath = viewModel.agentBridge.detectedCLIs[selectedBackend]

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("本地推理后端", "Local Agent Backend"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(L("重新扫描", "Rescan")) {
                    viewModel.agentBridge.refreshDetectedCLIs()
                    viewModel.refreshModelsForCurrentBackend(force: true, autoSelectIfStale: false)
                }
                .controlSize(.small)
            }

            Picker(L("推理后端", "Backend"), selection: backendBinding) {
                ForEach(AgentBackendKind.allCases) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 6) {
                if let detectedPath {
                    Text(L("✅ 已检测到: \(detectedPath)", "✅ Detected: \(detectedPath)"))
                        .font(.caption)
                        .foregroundStyle(.green)
                } else if selectedBackend == .ollama {
                    Text(L(
                        "⚠️ 未检测到 ollama CLI（将直接连接本地 http://127.0.0.1:11434）",
                        "⚠️ ollama CLI not found on PATH (will connect directly to http://127.0.0.1:11434)"
                    ))
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Text(L("⚠️ 未检测到，可手动指定路径", "⚠️ Not found on PATH; specify a custom binary path below"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Text(L(
                "提示：agy 回答质量高且支持本地目录（热会话首字约 5-10s）；Ollama 本地离线极速（首字 <1s，零网络依赖）。",
                "Tip: agy offers strong answers with local folder support (~5-10s warm TTFT); Ollama runs fully offline with <1s first token."
            ))
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Text(L("自定义路径", "Custom Path"))
                    .font(.callout)
                    .frame(width: 86, alignment: .leading)
                TextField(
                    L("留空自动使用检测路径，例如 ~/.local/bin/agy", "Leave blank to auto-detect, e.g. ~/.local/bin/agy"),
                    text: $contextStore.settings.customBinaryPath
                )
                    .textFieldStyle(.roundedBorder)
                Button(L("浏览…", "Browse…")) {
                    pickCustomBinary()
                }
                .controlSize(.small)
            }
        }
    }

    private var modelSection: some View {
        let backend = viewModel.contextStore.settings.backend
        let detected = viewModel.agentBridge.discoveredModels[backend] ?? []
        let discoveryState = viewModel.agentBridge.modelDiscoveryState[backend] ?? .idle
        let isLoading = (discoveryState == .loading)
        let displayedModels: [DiscoveredModel] = !detected.isEmpty
            ? detected
            : backend.suggestedModels.map { DiscoveredModel(id: $0) }

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("模型选择（优先检测本机实际可用模型）", "Model Selection (Detected from Local CLI)"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(L("刷新模型列表", "Refresh Models")) {
                    viewModel.refreshModelsForCurrentBackend(force: true, autoSelectIfStale: false)
                }
                .controlSize(.small)
                .disabled(isLoading)
            }

            modelDiscoveryStatusRow(state: discoveryState, hasDetected: !detected.isEmpty)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(displayedModels) { model in
                        let isSelected = viewModel.contextStore.settings.modelName == model.id
                        Button {
                            viewModel.contextStore.settings.modelName = model.id
                            viewModel.contextStore.save()
                        } label: {
                            Text(model.pillLabel)
                                .font(.caption.weight(isSelected ? .semibold : .regular))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    isSelected ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(model.detail ?? model.id)
                    }
                }
            }

            HStack(spacing: 8) {
                Text(L("模型名称", "Model ID"))
                    .font(.callout)
                    .frame(width: 86, alignment: .leading)
                TextField(L("输入任意模型 ID", "Enter any model ID"), text: $contextStore.settings.modelName)
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    @ViewBuilder
    private func modelDiscoveryStatusRow(state: ModelDiscoveryState, hasDetected: Bool) -> some View {
        switch state {
        case .loading:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text(L("正在检测当前后端实际可用的模型…", "Detecting available models for this backend..."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .loaded(let count, let source):
            Text(L("已从 \(source) 检测到 \(count) 个可用模型", "Detected \(count) available model(s) from \(source)"))
                .font(.caption)
                .foregroundStyle(.green)
        case .unavailable(let reason):
            Text(L(
                "未检测到真实模型列表（\(reason)），当前显示参考模型，也可在下方手动输入。",
                "Could not detect live models (\(reason)). Showing fallback suggestions, or enter any model ID below."
            ))
                .font(.caption)
                .foregroundStyle(.orange)
        case .idle:
            if !hasDetected {
                Text(L("点击「刷新模型列表」检测当前后端实际存在的模型。", "Click \"Refresh Models\" to detect models available on this Mac."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var audioAndOverlaySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("语音识别与悬浮窗外观", "Speech Recognition & Overlay Appearance"))
                .font(.subheadline.weight(.semibold))

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text(L("音频源", "Audio Source"))
                        .frame(width: 112, alignment: .trailing)
                    Picker(L("音频源", "Audio Source"), selection: $contextStore.settings.audioSource) {
                        ForEach(AudioSourceMode.allCases) { source in
                            Text(source.displayName).tag(source)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: contextStore.settings.audioSource) { _, _ in
                        contextStore.save()
                    }
                }

                GridRow {
                    Text(L("默认识别语言", "Speech Locale"))
                        .frame(width: 112, alignment: .trailing)
                    Picker(L("默认识别语言", "Speech Locale"), selection: $contextStore.settings.asrMode) {
                        ForEach(ASRMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: contextStore.settings.asrMode) { _, _ in
                        viewModel.syncAudioConfigurationAndSave()
                    }
                }

                GridRow {
                    Text(L("停顿触发阈值", "Pause Threshold"))
                        .frame(width: 112, alignment: .trailing)
                    HStack(spacing: 10) {
                        Slider(
                            value: $contextStore.settings.pauseThresholdSeconds,
                            in: 0.8...3.0,
                            step: 0.1
                        )
                        .onChange(of: contextStore.settings.pauseThresholdSeconds) { _, _ in
                            viewModel.syncAudioConfigurationAndSave()
                        }
                        Text(String(format: "%.1fs", contextStore.settings.pauseThresholdSeconds))
                            .font(.system(.callout, design: .monospaced))
                            .frame(width: 44, alignment: .trailing)
                    }
                }

                GridRow {
                    Text(L("悬浮窗透明度", "Overlay Opacity"))
                        .frame(width: 112, alignment: .trailing)
                    HStack(spacing: 10) {
                        Slider(
                            value: $contextStore.settings.overlayOpacity,
                            in: 0.65...1.0,
                            step: 0.01
                        )
                        .onChange(of: contextStore.settings.overlayOpacity) { _, _ in
                            contextStore.save()
                        }
                        Text("\(Int((contextStore.settings.overlayOpacity * 100).rounded()))%")
                            .font(.system(.callout, design: .monospaced))
                            .frame(width: 44, alignment: .trailing)
                    }
                }

                GridRow {
                    Text(L("防录屏保护", "Hide from Capture"))
                        .frame(width: 112, alignment: .trailing)
                    Toggle(
                        L("录屏与屏幕共享时隐藏本应用窗口", "Hide InterviewCue windows from screen recording & sharing"),
                        isOn: Binding(
                            get: { viewModel.contextStore.settings.excludeFromScreenCapture },
                            set: { viewModel.setExcludeFromScreenCapture($0) }
                        )
                    )
                    .toggleStyle(.switch)
                }
            }
        }
    }

    // MARK: - Helpers

    private var uiLanguageBinding: Binding<UILanguage> {
        Binding(
            get: { viewModel.contextStore.settings.uiLanguage },
            set: { newLanguage in
                viewModel.setUILanguage(newLanguage)
            }
        )
    }

    private var backendBinding: Binding<AgentBackendKind> {
        Binding(
            get: { viewModel.contextStore.settings.backend },
            set: { newBackend in
                let oldBackend = viewModel.contextStore.settings.backend
                let currentModel = viewModel.contextStore.settings.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
                let oldDiscoveredIDs = Set((viewModel.agentBridge.discoveredModels[oldBackend] ?? []).map(\.id))
                viewModel.contextStore.settings.backend = newBackend

                let shouldReplaceModel = currentModel.isEmpty
                    || currentModel == oldBackend.defaultModel
                    || oldBackend.suggestedModels.contains(currentModel)
                    || oldDiscoveredIDs.contains(currentModel)

                if shouldReplaceModel {
                    if let cachedNew = viewModel.agentBridge.discoveredModels[newBackend], !cachedNew.isEmpty {
                        viewModel.contextStore.settings.modelName = AgentBridge.chooseModel(
                            for: newBackend,
                            requested: "",
                            available: cachedNew
                        ).model
                    } else {
                        viewModel.contextStore.settings.modelName = newBackend.defaultModel
                    }
                }
                viewModel.contextStore.save()
                viewModel.refreshModelsForCurrentBackend(force: false, autoSelectIfStale: true)
            }
        )
    }

    private var statusIndicatorView: some View {
        HStack(spacing: 6) {
            if viewModel.agentBridge.state.isBusy {
                ProgressView()
                    .controlSize(.small)
            } else {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
            }
            Text(viewModel.agentBridge.state.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var statusColor: Color {
        switch viewModel.agentBridge.state {
        case .ready:
            return .green
        case .warmingUp:
            return .yellow
        case .streaming:
            return .blue
        case .error:
            return .red
        case .idle:
            return .gray
        }
    }

    private func pickAndImportResumeFiles() {
        let panel = NSOpenPanel()
        panel.title = L("选择简历或项目背景文档", "Select Resume or Background Documents")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true

        var contentTypes: [UTType] = [.pdf, .plainText, .rtf, .json]
        if let mdType = UTType(filenameExtension: "md") {
            contentTypes.append(mdType)
        }
        panel.allowedContentTypes = contentTypes

        guard panel.runModal() == .OK else { return }

        var importedFiles: [String] = []
        var errors: [String] = []
        for url in panel.urls {
            do {
                try viewModel.contextStore.importDocument(from: url)
                importedFiles.append(url.lastPathComponent)
            } catch {
                errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }

        if !importedFiles.isEmpty {
            let sep = lang.isChinese ? "、" : ", "
            viewModel.setupImportNotice = L(
                "已导入：\(importedFiles.joined(separator: sep))",
                "Imported: \(importedFiles.joined(separator: sep))"
            )
        }
        viewModel.setupImportError = errors.isEmpty ? nil : errors.joined(separator: "; ")
    }

    private func pickAndScanBackgroundDirectory() {
        let panel = NSOpenPanel()
        panel.title = L("选择本地简历 / 项目文档文件夹", "Select Local Resume / Notes Folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let folderURL = panel.url else { return }

        do {
            let digest = try viewModel.contextStore.scanBackgroundDirectory(folderURL)
            viewModel.setupImportNotice = L(
                "已绑定目录 \(folderURL.lastPathComponent)，提取摘要 \(digest.count) 字符。",
                "Bound folder \(folderURL.lastPathComponent) (\(digest.count) chars extracted)."
            )
            viewModel.setupImportError = nil
        } catch {
            viewModel.setupImportError = error.localizedDescription
        }
    }

    private func pickCustomBinary() {
        let panel = NSOpenPanel()
        panel.title = L("选择本地 Agent CLI 可执行文件", "Select Local Agent CLI Executable")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        viewModel.contextStore.settings.customBinaryPath = url.path
        viewModel.contextStore.save()
        viewModel.refreshModelsForCurrentBackend(force: true, autoSelectIfStale: false)
    }
}
