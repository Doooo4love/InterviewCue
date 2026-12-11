# macOS 开源 / 免费面试提词助手横向调研与 InterviewCue 方案说明

> **调研基准时间**：2026-11-24（所有仓库 Star 数、开源协议、最近推送时间及实现细节均于当日通过 GitHub API、原始源码及官方文档实测核验）  
> **结论摘要**：经深度核查 **12 个主流项目（覆盖 14 个 GitHub 仓库及衍生生态工具）**，市面上**目前没有任何真正免费且开源（OSI 认证）的工具能够开箱即用同时满足以下 6 项需求**——特别是 **macOS 状态栏一键显隐悬浮窗 + 本地 CLI Agent（`agy` / `codex` / `claude`）常驻预热 + 公司/岗位 JD 与个人背景目录注入 + 严格跟随考官语种的第一人称口语化提词**。因此，我们构建了原生的 **`InterviewCue.app`**。

---

## 一、 用户 6 项核心需求标尺

1. **需求 ①（macOS 桌面悬浮窗）**：可在视频会议或桌面最顶层稳定悬浮展示提词内容。
2. **需求 ②（macOS 状态栏开关）**：Mac 顶部菜单栏（Menu Bar）常驻图标，可一键打开/关闭悬浮窗与监听开关，隐藏窗口不终止后台。
3. **需求 ③（实时听考官语音 → 口语化参考回答）**：直采面试官系统音频转写，自动生成自然流畅、可直接照念的第一人称口语答案。
4. **需求 ④（语种自动匹配）**：考官使用英文提问即用英文口语作答，使用中文提问即用中文口语作答，无需人工反复切 Prompt。
5. **需求 ⑤（了解个人背景的本地 CLI Agent 驱动）**：直接驱动本机已认证的 `agy`（Antigravity CLI）、`codex`（Codex CLI）、`claude`（Claude Code CLI）或离线 `Ollama`，并结合简历文档与本地资料目录作答。
6. **需求 ⑥（公司/岗位 JD 背景 + 轻量高速模型 + 真免费开源）**：支持赛前录入公司、岗位、轮次与 JD 要求，默认采用轻量低延迟模型，代码真正开源且无付费功能墙。

---

## 二、 现有开源 / 免费工具横向评估矩阵

> `✅ 满足` ｜ `⚠️ 部分满足 / 有明显前提限制` ｜ `❌ 不满足`

| 项目名称 & 仓库 | Stars / 协议 / 最近推送 | 技术栈 | ① 悬浮窗 | ② Mac 状态栏开关 | ③ 实时语音→口语答案 | ④ 语种自动匹配 | ⑤ 本地 CLI (`agy`/`codex`/`claude`) + 背景 | ⑥ 公司/JD + 轻量模型 + 真免费开源 | 实证核心差距 |
|---|---|---|:---:|:---:|:---:|:---:|:---:|:---:|---|
| **Pluely v1**<br>`iamsrikanthnani/pluely` | 2,800 ⭐<br>**v1 起闭源**<br>`2026-10-26` | Tauri + React | ✅ | ❌ | ✅ | ⚠️ | ❌ | ❌ | v1 闭源二进制；官方文档明确写明 **无菜单栏/托盘图标**；本地 CLI 属 Pro 付费功能（$15–$35/月或 $150 买断）且**不支持 `agy`**；Limited Pro 托管转写限 5 小时/月、300 次请求/月 |
| **Freely**<br>`lambdaflows/freely` | 18 ⭐<br>`GPL-3.0`<br>`2026-03-24` | Tauri 2 + Rust | ✅ | ❌ | ⚠️ | ⚠️ | ❌ | ⚠️ | Pluely 早期分叉，24 个未处理 Issue、代码停滞（最后提交 `2026-02-26`）；需 Rust/Cargo 工具链；源码无托盘菜单且无 `agy` |
| **Cheating Daddy**<br>`sohzm/cheating-daddy` | 5,693 ⭐<br>`GPL-3.0`<br>`2026-10-21` | Electron + JS | ✅ | ❌ | ⚠️ | ❌ | ❌ | ❌ | 纯云端 Gemini 2.0 Flash Live API Key；无状态栏托盘；不支持任何本地 CLI Agent；提示词偏 Markdown 列表且无自动语种镜像 |
| **Pickle Glass**<br>`pickle-com/glass` | **上游 404**<br>分叉 1–3 ⭐ (`GPL-3.0`) | Electron + JS | ⚠️ | ❌ | ⚠️ | ❌ | ❌ | ❌ | 原官方仓库已 404 下架；仅存零星低星个人分叉（如 `wanghelan/glass`），仍为 Electron + 云端 API，缺本地 CLI 与状态栏工作流 |
| **Interview_Copilot**<br>`wenayy/Interview_Copilot` | 2 ⭐<br>**无 LICENSE**<br>`2026-08-15` | 原生 Swift + AppKit | ✅ | ✅ | ✅ | ❌ | ❌ | ❌ | 虽为原生 Swift + 状态栏，但**无开源协议**、仅支持 OpenAI/Anthropic/Gemini HTTP API（无任何本地 CLI）、未强制双语镜像、无公司/轮次结构化配置 |
| **Stealth**<br>`vortechron/stealth` | 6 ⭐<br>`MIT`<br>`2026-07-03` | 原生 Swift / SwiftUI | ✅ | ✅ | ⚠️ | ❌ | ❌ | ❌ | 强绑定付费 OpenAI Realtime API WebSocket；仅支持英文（Phase 1）；无自动提问检测；无简历与公司/岗位 JD 配置 |
| **Ghostbar**<br>`rbc33/Ghostbar` | 113 ⭐<br>**仓库无 LICENSE**<br>`2026-07-31` | 原生 Swift + AppKit | ✅ | ✅ | ❌ | ❌ | ❌ | ❌ | 仅麦克风 `whisper-cpp` 按键输入，**无系统音频采集**（听不到考官）；无实时自动提词；不支持 `agy`/`codex`/`claude` CLI；仓库实无 LICENSE 文件 |
| **Natively**<br>`Natively-AI-assistant/natively-cluely-ai-assistant`<br>(`BrdgAI/Natively`) | 上游 3,375 ⭐ (`2026-11-24`)<br>**专有许可**<br>(`BrdgAI` 8 ⭐ 停更) | Electron + Rust | ✅ | ⚠️ | ✅ | ⚠️ | ⚠️ | ❌ | 上游于 2026-06-01 切换为 *Personal Use Source License v1.0*（**非开源**）；**简历、JD Role Insight、自定义模式均属 Pro 付费功能**；隐身模式会销毁托盘；Antigravity/Codex 实为 OAuth 直连云端接口而非本地 CLI 进程 |
| **Ecoute**<br>`SevaSk/ecoute` | 6,025 ⭐<br>`MIT`<br>`2026-04-08` | Python + Tkinter | ❌ | ❌ | ⚠️ | ❌ | ❌ | ❌ | 面向 Windows 开发（未针对 macOS 适配）；无状态栏开关；无本地 CLI Agent；离线默认 `tiny` 模型仅限英文 |
| **Hyprnote / Char → Anarlog**<br>`fastrepl/anarlog` (`char` 404) | 9,980 ⭐<br>`MIT`（含商业模块）<br>`2026-11-24` | Tauri v2 + Rust | ❌ | ⚠️ | ❌ | ❌ | ❌ | ❌ | 已更名为开源会议纪要工具 `anarlog`（Granola 替代），定位是会议记录与摘要，并非面试口语提词器，无 `agy`/`codex`/`claude` 面试教练工作流 |
| **Open-Cluely (shubhamshnd)**<br>`shubhamshnd/Open-Cluely` | 198 ⭐<br>**无 LICENSE**<br>`2026-09-24` | Electron + JS | ✅ | ❌ | ⚠️ | ❌ | ❌ | ❌ | 以 Windows 为主目标（`GoogleChrome.exe`）；无开源协议；强依赖 Gemini + AssemblyAI Key，无本地 ASR/CLI 与 macOS 状态栏 |
| **OpenCluely (TechyCSR)**<br>`TechyCSR/OpenCluely` | 1,218 ⭐<br>`Apache-2.0`<br>`2026-11-02` | Electron + JS | ✅ | ❌ | ⚠️ | ⚠️ | ❌ | ❌ | macOS 无预编译包需源码运行；目前仅接入 Gemini API Key（多后端与本地模型仍在 Planned）；偏刷题/DSA 截图，无状态栏开关 |
| **NexQ**<br>`naxhq/NexQ` | 151 ⭐<br>`MIT`<br>`2026-11-24` | Tauri 2 + Rust + React | ⚠️ | ⚠️ | ⚠️ | ⚠️ | ⚠️ | ⚠️ | 最接近的开源项目，但源码核验存在硬伤：① `acp/launch.rs` 中 `find_agy()` 在 macOS 下依然要求 `.exe` 后缀导致 `agy` 失效；② 文档明确 Auto-Answer **禁用**个人笔记源；③ 默认 `Interview` 为第三人称总结提示；④ macOS 仍为未公证 Apple Silicon Beta，空闲托盘不能直接开关悬浮窗 |

---

## 三、 关键事实依据摘录（均来自源码与官方文档实测）

1. **Pluely v1 (`iamsrikanthnani/pluely`)**
   - 闭源声明（`README.md`）：*"Pluely v1 and later are proprietary, closed-source software distributed as binaries."*
   - 无菜单栏图标（`docs.pluely.com/docs/features/stealth-privacy`）：*"Pluely has no menu bar or tray icon, so nothing on screen gives it away."*
   - CLI 与用量限制（`pluely.com/pricing` & `docs.pluely.com/docs/settings/connect-a-cli`）：CLI 接入标为 *"This is a Pro feature"*，支持 Claude Code / Gemini CLI / OpenAI Codex / Qwen Code / Ollama（不含 `agy`）；Limited Pro（$15/月）限制 5 小时/月实时转写与 300 次 AI 请求/月。
2. **Freely (`lambdaflows/freely`)**
   - 仓库元数据：18 stars、24 open issues、`GPL-3.0`，主分支代码自 `2026-02-26` 后无实质更新。
   - 源码核查：`freely/src-tauri/src/lib.rs` 与 `window.rs` 无任何 Tray/Menu Bar 逻辑；`agents.rs` 仅含 `run_claude`、`run_codex`、`run_gemini`，无 `agy`。
3. **NexQ (`naxhq/NexQ`)**
   - `agy` 在 macOS 上的实现缺陷（`src-tauri/src/llm/cli_agent/acp/launch.rs`）：`find_agy()` 在 `#[cfg(not(windows))]` 下运行 `which agy` 后调用 `first_exe()`，而 `first_exe()` 硬编码过滤 `p.extension().eq_ignore_ascii_case("exe")`，在 macOS 下无法匹配无扩展名的 `agy` 可执行文件。
   - 自动作答数据源限制（`docs/user-guide/claude-subscription.md`）：*"Automatic answers (detected questions, summaries, action items) never use your sources."*
   - 面试提示词定位（`src/lib/scenarios.ts`）：`interview` 模板为 *"Summarize candidate responses / Maintain a neutral, objective tone"*，面向记录员而非第一人称口语提词。
4. **Natively (`Natively-AI-assistant/natively-cluely-ai-assistant` & `BrdgAI/Natively`)**
   - 协议变更（`LICENSE`）：2026-06-01 起改用专有个人源码协议，明确声明 *"Natively is source-available, not open source"*。
   - Pro 门槛（`README.md`）：`Resume & context`、`Custom Context & Notes`、`JD Role Insight` 均为 Pro 功能；`AntigravityService.ts` 与 `CodexCliService.ts` 均为 OAuth 直连 HTTP SSE 接口，而非本地 CLI 进程。
5. **其余原生 Swift 对比项目 (`Interview_Copilot` / `Stealth` / `Ghostbar`)**
   - `wenayy/Interview_Copilot`（2 ⭐）与 `rbc33/Ghostbar`（113 ⭐）在 GitHub 仓库根目录均未放置 `LICENSE` 文件；三者中没有任何一款支持 `agy`、`codex`、`claude` 本地 CLI Agent。
   - `vortechron/stealth`（6 ⭐，`MIT`）写死 OpenAI Realtime WebSocket 且明确为 *English only*、手动触发。
6. **2026 生态补充扫描**
   - `Blueturboguy07/cue`（1,562 ⭐，`GPL-3.0`）：README 明确 Chromium 系统音频回环仅 Windows 可用，macOS 无法捕捉对方（`Them`）声音。
   - `iskandaryv/meetingly-ai`（672 ⭐，`Apache-2.0`）：Auto-answer 属付费 Lite/Pro 功能，且仅接 OpenAI / OpenRouter / Ollama HTTP API，不支持本地 CLI Agent。
   - `Prat011/free-cluely`（1,714 ⭐，`Apache-2.0`）：Electron 架构，仅支持 Gemini API Key / Ollama，无本地 CLI 与状态栏一键切换。

---

## 四、 我们构建的定制方案：`InterviewCue.app`

为彻底解决上述开源工具在 macOS 上的架构错配与功能断层，我们在当前仓库构建了原生 macOS 应用 **`InterviewCue.app`**（Swift 6 工具链 / macOS 14+，`Package.swift` 零外部第三方包依赖，全量代码本地开源可控）：

| 用户需求 | `InterviewCue.app` 对应实现模块 | 核心设计亮点 |
|---|---|---|
| **① macOS 桌面悬浮窗** | [FloatingOverlayPanel.swift](Sources/InterviewCue/UI/FloatingOverlayPanel.swift)<br>[OverlayContentView.swift](Sources/InterviewCue/UI/OverlayContentView.swift) | 原生 `NSPanel`（`.floating`、`[.canJoinAllSpaces, .fullScreenAuxiliary]`、`.nonactivatingPanel`、`canBecomeKey = true`），居顶居中靠近摄像头且支持平滑拖动并自动记忆位置；采用 `.hudWindow` 暗色毛玻璃材质，提供可选的 `NSWindow.sharingType = .none` 防录屏/屏幕共享隐藏开关与滚动卡片式提词流 |
| **② 状态栏打开/关闭** | [AppDelegate.swift](Sources/InterviewCue/AppDelegate.swift)<br>[HotkeyManager.swift](Sources/InterviewCue/Services/HotkeyManager.swift)<br>[bundle_app.sh](scripts/bundle_app.sh) | 配置 `LSUIElement = true`（无 Dock 图标）；`NSStatusItem` 菜单实时动态同步：`显示/隐藏悬浮提词窗 (⌥Space)`、`开始/暂停监听考官语音 (⌘⇧L)`、`防录屏与屏幕共享隐藏`、`配置公司岗位与个人背景…`、`预热 / 重置本地 Agent`、`修复系统录音权限（清理旧授权并重启）`、`退出 (⌘Q)`；点击关闭按钮仅隐藏窗口，后台不退出 |
| **③ 实时听音 → 口语答案** | [AudioTranscriptionService.swift](Sources/InterviewCue/Services/AudioTranscriptionService.swift) | `ScreenCaptureKit`（`SCStream`，开启 `excludesCurrentProcessAudio`）捕获系统/会议音频 + `AVAudioEngine` 可选麦克风混合，统一重采样为 16kHz Float32 PCM；内置约 50 秒滚动续期绕开 Apple Speech 60 秒限制，支持 `1.4s` 停顿自动触发及 `⌘⇧Return` 立即作答 |
| **④ 语种自动匹配** | [AgentBridge.swift](Sources/InterviewCue/Services/AgentBridge.swift) (`InterviewPromptBuilder`) | 通过 `languageHint(for:)` 检测考官问题语种并注入硬约束：英文问 → 自然英文口语；中文问 → 自然中文普通话/粤语口语；日文问 → 自然日语口语；输出 2–3 段 30–45 秒第一人称自然口语，无 `#` 标题和 AI 套话，并配一键追问芯片（`精简到30秒` / `结合我经历举例` / `补充核心细节` / `中/英切换`） |
| **⑤ 本地 CLI + 个人背景** | [AgentBridge.swift](Sources/InterviewCue/Services/AgentBridge.swift)<br>[ContextStore.swift](Sources/InterviewCue/Services/ContextStore.swift) | 自动补全 `.app` 缺失的 shell `PATH`（扫描 `~/.local/bin`、`/opt/homebrew/bin`、`/usr/local/bin`、`~/.npm-global/bin`），原生支持 **`agy`（常驻温热 `stream-json` 守护进程 + `--add-dir`）**、**`codex`**、**`claude`（`--resume` 会话复用）** 与离线 **`Ollama`**；预热将系统指令与背景预载至上下文，实战作答禁用工具调用实现 ~1 秒级流式吐字 |
| **⑥ 公司/JD + 轻量模型** | [AppModels.swift](Sources/InterviewCue/Models/AppModels.swift)<br>[SetupWindowView.swift](Sources/InterviewCue/UI/SetupWindowView.swift) | 三栏设置窗口（公司与岗位背景 / 个人详细背景 / 本地 Agent 与语音）支持导入 `.pdf`（`PDFKit`）/`.md`/`.txt`/`.json` 与本地背景文件夹扫描（25,000 字符摘要持久化至 `~/Library/Application Support/InterviewCue/`）；默认内置高速轻量模型：`gemini-4-hydrogen-low`（`agy`，支持 `agy models` 动态探测与自动回退）、`gpt-5-codex-mini`（`codex`）、`haiku`（`claude`）、`qwen2.5:7b`（`ollama`） |
