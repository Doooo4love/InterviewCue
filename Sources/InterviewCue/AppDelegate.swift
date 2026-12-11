import AppKit
import SwiftUI

/// Menu bar status item controller, floating HUD panel owner, and lifecycle coordinator.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    public let viewModel = AppViewModel()

    private var statusItem: NSStatusItem?
    private let statusMenu = NSMenu()

    private var overlayPanel: FloatingOverlayPanel?
    private var setupWindow: NSWindow?
    private var appNapActivity: NSObjectProtocol?

    private let toggleOverlayMenuItem = NSMenuItem()
    private let toggleListeningMenuItem = NSMenuItem()
    private let toggleCaptureProtectionMenuItem = NSMenuItem()
    private let openSetupMenuItem = NSMenuItem()
    private let warmUpMenuItem = NSMenuItem()
    private let resetScreenCaptureMenuItem = NSMenuItem()
    private let languageMenuItem = NSMenuItem()
    private let languageSubmenu = NSMenu()
    private let languageSystemItem = NSMenuItem()
    private let languageChineseItem = NSMenuItem()
    private let languageEnglishItem = NSMenuItem()
    private let quitMenuItem = NSMenuItem()

    public func applicationDidFinishLaunching(_ notification: Notification) {
        AppLocalization.set(viewModel.contextStore.settings.uiLanguage)

        appNapActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "InterviewCue live interview assistant"
        )

        if CommandLine.arguments.contains("--stress-test-audio") {
            Task { @MainActor in
                let ok = await AudioStressTestRunner.run()
                Foundation.exit(ok ? 0 : 1)
            }
            return
        }

        setupMainMenu()
        bindViewModelCallbacks()
        setupStatusBarItem()
        applyLocalization()
        setupOverlayPanel()

        viewModel.hotkeyManager.registerDefaultHotkeys()

        let settings = viewModel.contextStore.settings
        let hasDetectedCLI = viewModel.agentBridge.detectedCLIs[settings.backend] != nil
        let hasCustomPath = !settings.customBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasDetectedCLI || hasCustomPath {
            viewModel.warmUpAgent()
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        viewModel.hotkeyManager.unregisterAll()
        viewModel.audioService.stopListening()
        viewModel.agentBridge.stopSession()
        if let activity = appNapActivity {
            ProcessInfo.processInfo.endActivity(activity)
            appNapActivity = nil
        }
    }

    // MARK: - NSMenuDelegate

    public func menuNeedsUpdate(_ menu: NSMenu) {
        applyLocalization()
    }

    // MARK: - Setup Helpers

    /// Provides standard Cmd+C/V/X/A/Q responder actions for TextFields in accessory mode.
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: AppLocalization.t("退出 InterviewCue", "Quit InterviewCue"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: AppLocalization.t("编辑", "Edit"))
        editMenu.addItem(withTitle: AppLocalization.t("撤销", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: AppLocalization.t("重做", "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: AppLocalization.t("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: AppLocalization.t("拷贝", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: AppLocalization.t("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: AppLocalization.t("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApplication.shared.mainMenu = mainMenu
    }

    private func bindViewModelCallbacks() {
        viewModel.onOverlayVisibilityChanged = { [weak self] visible in
            self?.syncOverlayVisibility(visible)
        }

        viewModel.onOpenSetupRequested = { [weak self] in
            self?.showSetupWindow()
        }

        viewModel.onListeningStateChanged = { [weak self] listening in
            self?.updateStatusBarIcon(isListening: listening)
        }

        viewModel.onScreenCaptureExclusionChanged = { [weak self] exclude in
            self?.applyScreenCaptureExclusion(exclude)
        }

        viewModel.onUILanguageChanged = { [weak self] _ in
            self?.setupMainMenu()
            self?.applyLocalization()
        }
    }

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        updateStatusBarIcon(isListening: viewModel.audioService.isListening)

        toggleOverlayMenuItem.target = self
        toggleOverlayMenuItem.action = #selector(handleToggleOverlay(_:))

        toggleListeningMenuItem.target = self
        toggleListeningMenuItem.action = #selector(handleToggleListening(_:))

        toggleCaptureProtectionMenuItem.target = self
        toggleCaptureProtectionMenuItem.action = #selector(handleToggleCaptureProtection(_:))

        openSetupMenuItem.target = self
        openSetupMenuItem.action = #selector(handleOpenSetup(_:))
        openSetupMenuItem.keyEquivalent = ","

        warmUpMenuItem.target = self
        warmUpMenuItem.action = #selector(handleWarmUpAgent(_:))
        warmUpMenuItem.keyEquivalent = "r"

        resetScreenCaptureMenuItem.target = self
        resetScreenCaptureMenuItem.action = #selector(handleResetScreenCapturePermission(_:))

        languageSystemItem.target = self
        languageSystemItem.action = #selector(handleSelectSystemLanguage(_:))
        languageChineseItem.target = self
        languageChineseItem.action = #selector(handleSelectChineseLanguage(_:))
        languageEnglishItem.target = self
        languageEnglishItem.action = #selector(handleSelectEnglishLanguage(_:))

        languageSubmenu.addItem(languageSystemItem)
        languageSubmenu.addItem(languageChineseItem)
        languageSubmenu.addItem(languageEnglishItem)
        languageMenuItem.submenu = languageSubmenu

        quitMenuItem.target = self
        quitMenuItem.action = #selector(handleQuit(_:))
        quitMenuItem.keyEquivalent = "q"

        statusMenu.delegate = self
        statusMenu.addItem(toggleOverlayMenuItem)
        statusMenu.addItem(toggleListeningMenuItem)
        statusMenu.addItem(toggleCaptureProtectionMenuItem)
        statusMenu.addItem(NSMenuItem.separator())
        statusMenu.addItem(openSetupMenuItem)
        statusMenu.addItem(warmUpMenuItem)
        statusMenu.addItem(resetScreenCaptureMenuItem)
        statusMenu.addItem(languageMenuItem)
        statusMenu.addItem(NSMenuItem.separator())
        statusMenu.addItem(quitMenuItem)

        item.menu = statusMenu
    }

    private func applyLocalization() {
        let selectedLang = viewModel.contextStore.settings.uiLanguage
        AppLocalization.set(selectedLang)

        statusItem?.button?.toolTip = AppLocalization.t(
            "InterviewCue · 面试实时口语提词助手",
            "InterviewCue · Live Interview Teleprompter"
        )
        setupWindow?.title = AppLocalization.t(
            "InterviewCue · 面试背景与本地 Agent 配置",
            "InterviewCue · Context & Local Agent Setup"
        )

        let isOverlayOpen = overlayPanel?.isVisible ?? viewModel.isOverlayVisible
        toggleOverlayMenuItem.title = isOverlayOpen
            ? AppLocalization.t("隐藏悬浮提词窗 (⌥Space)", "Hide Floating Overlay (⌥Space)")
            : AppLocalization.t("显示悬浮提词窗 (⌥Space)", "Show Floating Overlay (⌥Space)")

        let isListening = viewModel.audioService.isListening
        toggleListeningMenuItem.title = isListening
            ? AppLocalization.t("暂停监听 (⌘⇧L)", "Pause Listening (⌘⇧L)")
            : AppLocalization.t("开始监听考官语音 (⌘⇧L)", "Start Listening (⌘⇧L)")

        toggleCaptureProtectionMenuItem.title = AppLocalization.t("防录屏与屏幕共享隐藏", "Hide from Screen Capture")
        toggleCaptureProtectionMenuItem.state = viewModel.contextStore.settings.excludeFromScreenCapture ? .on : .off

        openSetupMenuItem.title = AppLocalization.t("配置公司岗位与个人背景…", "Configure Context & Agent…")
        warmUpMenuItem.title = AppLocalization.t("预热 / 重置本地 Agent", "Warm Up / Reset Local Agent")
        resetScreenCaptureMenuItem.title = AppLocalization.t(
            "修复系统录音权限（清理旧授权并重启）",
            "Fix Screen Recording Permission (Reset & Relaunch)"
        )

        languageMenuItem.title = AppLocalization.t("界面语言 / Language", "UI Language / 界面语言")
        languageSystemItem.title = AppLocalization.t("跟随系统", "Follow System")
        languageChineseItem.title = "中文"
        languageEnglishItem.title = "English"
        languageSystemItem.state = selectedLang == .system ? .on : .off
        languageChineseItem.state = selectedLang == .zhHans ? .on : .off
        languageEnglishItem.state = selectedLang == .en ? .on : .off

        quitMenuItem.title = AppLocalization.t("退出 InterviewCue (⌘Q)", "Quit InterviewCue (⌘Q)")
    }

    private func setupOverlayPanel() {
        let rootView = OverlayContentView(viewModel: viewModel)
        let panel = FloatingOverlayPanel(
            excludeFromScreenCapture: viewModel.contextStore.settings.excludeFromScreenCapture,
            rootView: rootView
        )
        panel.onPanelClosed = { [weak self] in
            self?.viewModel.setOverlayVisible(false, notifyDelegate: false)
        }
        overlayPanel = panel
        viewModel.setOverlayVisible(true, notifyDelegate: false)
        panel.makeKeyAndOrderFront(nil)
    }

    private func updateStatusBarIcon(isListening: Bool) {
        let symbolName = isListening ? "waveform.and.mic" : "text.bubble.fill"
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "InterviewCue") {
            image.isTemplate = true
            statusItem?.button?.image = image
        } else {
            statusItem?.button?.title = isListening ? "🎙" : "💬"
        }
    }

    private func syncOverlayVisibility(_ visible: Bool) {
        guard let panel = overlayPanel else { return }
        if visible {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderOut(nil)
        }
    }

    private func showSetupWindow() {
        if setupWindow == nil {
            let setupView = SetupWindowView(viewModel: viewModel)
            let hostingController = NSHostingController(rootView: setupView)
            let window = NSWindow(contentViewController: hostingController)
            window.title = AppLocalization.t(
                "InterviewCue · 面试背景与本地 Agent 配置",
                "InterviewCue · Context & Local Agent Setup"
            )
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 700, height: 580))
            window.isReleasedWhenClosed = false
            window.sharingType = viewModel.contextStore.settings.excludeFromScreenCapture ? .none : .readOnly
            window.center()
            setupWindow = window
        }

        setupWindow?.title = AppLocalization.t(
            "InterviewCue · 面试背景与本地 Agent 配置",
            "InterviewCue · Context & Local Agent Setup"
        )
        setupWindow?.sharingType = viewModel.contextStore.settings.excludeFromScreenCapture ? .none : .readOnly
        setupWindow?.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    private func applyScreenCaptureExclusion(_ exclude: Bool) {
        overlayPanel?.setExcludeFromScreenCapture(exclude)
        setupWindow?.sharingType = exclude ? .none : .readOnly
    }

    // MARK: - Menu Actions

    @objc private func handleToggleOverlay(_ sender: Any?) {
        viewModel.toggleOverlayVisibility()
    }

    @objc private func handleToggleListening(_ sender: Any?) {
        viewModel.toggleListening()
    }

    @objc private func handleToggleCaptureProtection(_ sender: Any?) {
        viewModel.toggleExcludeFromScreenCapture()
    }

    @objc private func handleOpenSetup(_ sender: Any?) {
        showSetupWindow()
    }

    @objc private func handleWarmUpAgent(_ sender: Any?) {
        viewModel.agentBridge.stopSession()
        viewModel.warmUpAgent()
    }

    @objc private func handleResetScreenCapturePermission(_ sender: Any?) {
        viewModel.audioService.resetStaleScreenCaptureTCCAndRelaunch()
    }

    @objc private func handleSelectSystemLanguage(_ sender: Any?) {
        viewModel.setUILanguage(.system)
    }

    @objc private func handleSelectChineseLanguage(_ sender: Any?) {
        viewModel.setUILanguage(.zhHans)
    }

    @objc private func handleSelectEnglishLanguage(_ sender: Any?) {
        viewModel.setUILanguage(.en)
    }

    @objc private func handleQuit(_ sender: Any?) {
        NSApplication.shared.terminate(nil)
    }
}
