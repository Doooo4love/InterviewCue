import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Three-tab macOS configuration window for Company/Role JD, Candidate Dossier, and Local Agent/Audio setup.
public struct SetupWindowView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var contextStore: ContextStore

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        self.contextStore = viewModel.contextStore
    }

    public var body: some View {
        VStack(spacing: 0) {
            TabView {
                companyRoleTab
                    .tabItem {
                        Label("公司与岗位背景", systemImage: "building.2")
                    }

                personalBackgroundTab
                    .tabItem {
                        Label("个人详细背景", systemImage: "person.text.rectangle")
                    }

                agentAndAudioTab
                    .tabItem {
                        Label("本地 Agent 与语音", systemImage: "cpu")
                    }
            }
            .padding(16)
        }
        .frame(minWidth: 660, minHeight: 540)
        .onDisappear {
            viewModel.contextStore.save()
        }
    }

    // MARK: - Tab 1: Company & Role

    private var companyRoleTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("提前输入目标公司、岗位要求与面试轮次，Agent 预热后即可在回答中自然贴合业务场景。")
                .font(.callout)
                .foregroundStyle(.secondary)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("公司名称")
                        .frame(width: 96, alignment: .trailing)
                    TextField("例如：字节跳动 / Stripe / OpenAI", text: $contextStore.settings.companyName)
                        .textFieldStyle(.roundedBorder)
                }

                GridRow {
                    Text("目标岗位")
                        .frame(width: 96, alignment: .trailing)
                    TextField("例如：高级后端架构师 / iOS Engineer", text: $contextStore.settings.roleTitle)
                        .textFieldStyle(.roundedBorder)
                }

                GridRow {
                    Text("面试轮次/备注")
                        .frame(width: 96, alignment: .trailing)
                    TextField("例如：技术二面、系统设计、英文 Behavioral", text: $contextStore.settings.interviewRoundNotes)
                        .textFieldStyle(.roundedBorder)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("岗位描述 (JD / 核心考察点)")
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
                Button("仅保存") {
                    viewModel.contextStore.save()
                }
                Button("保存并预热 Agent") {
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
            Text("填写个人经历、核心项目亮点与量化成果，或直接导入 PDF/Markdown 简历与项目笔记目录。")
                .font(.callout)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("个人详细背景 / 简历亮点")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("个人输入 \(candidateCount) 字 · 导入文件 \(importedCount) 字 · 共 \(totalCount) 字符")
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
                Button("导入简历文件 (.pdf/.md/.txt)") {
                    pickAndImportResumeFiles()
                }

                Button("绑定本地背景文件夹 (--add-dir)") {
                    pickAndScanBackgroundDirectory()
                }

                Button("清空导入内容", role: .destructive) {
                    viewModel.contextStore.clearImportedFiles()
                    viewModel.setupImportNotice = "已清空导入的文件与目录绑定。"
                    viewModel.setupImportError = nil
                }
                .disabled(importedCount == 0 && viewModel.contextStore.settings.backgroundDirectoryPath.isEmpty)

                Spacer()
            }

            if !viewModel.contextStore.settings.backgroundDirectoryPath.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.secondary)
                    Text("已绑定目录：\(viewModel.contextStore.settings.backgroundDirectoryPath)")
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
                    Text("已导入文档摘要预览")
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
                Button("保存并预热 Agent") {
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
                    Button("保存设置") {
                        viewModel.syncAudioConfigurationAndSave()
                    }
                    Button("立即测试并预热 Agent") {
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
                Text("本地推理后端")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("重新扫描") {
                    viewModel.agentBridge.refreshDetectedCLIs()
                }
                .controlSize(.small)
            }

            Picker("推理后端", selection: backendBinding) {
                ForEach(AgentBackendKind.allCases) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 6) {
                if let detectedPath {
                    Text("✅ 已检测到: \(detectedPath)")
                        .font(.caption)
                        .foregroundStyle(.green)
                } else if selectedBackend == .ollama {
                    Text("⚠️ 未检测到 ollama CLI（将直接连接本地 http://127.0.0.1:11434）")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Text("⚠️ 未检测到，可手动指定路径")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Text("提示：agy 回答质量最高且支持本地目录（热会话首字约 9-10s）；Ollama 本地离线极速（首字约 0.5s，零网络依赖）。")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Text("自定义路径")
                    .font(.callout)
                    .frame(width: 78, alignment: .leading)
                TextField("留空自动使用检测路径，例如 ~/.local/bin/agy", text: $contextStore.settings.customBinaryPath)
                    .textFieldStyle(.roundedBorder)
                Button("浏览…") {
                    pickCustomBinary()
                }
                .controlSize(.small)
            }
        }
    }

    private var modelSection: some View {
        let backend = viewModel.contextStore.settings.backend
        let suggested: [String] = (backend == .agy && !viewModel.agentBridge.availableAgyModels.isEmpty)
            ? viewModel.agentBridge.availableAgyModels
            : backend.suggestedModels

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("轻量快速模型 (推荐低延迟 Low / Mini 模型)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if backend == .agy {
                    Button("刷新模型列表") {
                        let customPath = viewModel.contextStore.settings.customBinaryPath
                        Task { @MainActor in
                            _ = await viewModel.agentBridge.refreshAgyModels(customBinaryPath: customPath, force: true)
                        }
                    }
                    .controlSize(.small)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(suggested, id: \.self) { model in
                        let isSelected = viewModel.contextStore.settings.modelName == model
                        Button {
                            viewModel.contextStore.settings.modelName = model
                            viewModel.contextStore.save()
                        } label: {
                            Text(model)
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
                    }
                }
            }

            HStack(spacing: 8) {
                Text("模型名称")
                    .font(.callout)
                    .frame(width: 78, alignment: .leading)
                TextField("输入任意模型 ID", text: $contextStore.settings.modelName)
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    private var audioAndOverlaySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("语音识别与悬浮窗外观")
                .font(.subheadline.weight(.semibold))

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("音频源")
                        .frame(width: 96, alignment: .trailing)
                    Picker("音频源", selection: $contextStore.settings.audioSource) {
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
                    Text("默认识别语言")
                        .frame(width: 96, alignment: .trailing)
                    Picker("默认识别语言", selection: $contextStore.settings.asrMode) {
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
                    Text("停顿触发阈值")
                        .frame(width: 96, alignment: .trailing)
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
                    Text("悬浮窗透明度")
                        .frame(width: 96, alignment: .trailing)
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
                    Text("防录屏保护")
                        .frame(width: 96, alignment: .trailing)
                    Toggle(
                        "录屏与屏幕共享时隐藏本应用窗口",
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

    private var backendBinding: Binding<AgentBackendKind> {
        Binding(
            get: { viewModel.contextStore.settings.backend },
            set: { newBackend in
                let oldBackend = viewModel.contextStore.settings.backend
                let currentModel = viewModel.contextStore.settings.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
                viewModel.contextStore.settings.backend = newBackend
                if currentModel.isEmpty
                    || currentModel == oldBackend.defaultModel
                    || oldBackend.suggestedModels.contains(currentModel) {
                    viewModel.contextStore.settings.modelName = newBackend.defaultModel
                }
                viewModel.contextStore.save()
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
        panel.title = "选择简历或项目背景文档"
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
            viewModel.setupImportNotice = "已导入：\(importedFiles.joined(separator: "、"))"
        }
        viewModel.setupImportError = errors.isEmpty ? nil : errors.joined(separator: "；")
    }

    private func pickAndScanBackgroundDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择本地简历 / 项目文档文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let folderURL = panel.url else { return }

        do {
            let digest = try viewModel.contextStore.scanBackgroundDirectory(folderURL)
            viewModel.setupImportNotice = "已绑定目录 \(folderURL.lastPathComponent)，提取摘要 \(digest.count) 字符。"
            viewModel.setupImportError = nil
        } catch {
            viewModel.setupImportError = error.localizedDescription
        }
    }

    private func pickCustomBinary() {
        let panel = NSOpenPanel()
        panel.title = "选择本地 Agent CLI 可执行文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        viewModel.contextStore.settings.customBinaryPath = url.path
        viewModel.contextStore.save()
    }
}
