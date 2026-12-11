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

    public func applicationDidFinishLaunching(_ notification: Notification) {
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
        let isOverlayOpen = overlayPanel?.isVisible ?? viewModel.isOverlayVisible
        toggleOverlayMenuItem.title = isOverlayOpen ? "隐藏悬浮提词窗 (⌥Space)" : "显示悬浮提词窗 (⌥Space)"

        let isListening = viewModel.audioService.isListening
        toggleListeningMenuItem.title = isListening ? "暂停监听 (⌘⇧L)" : "开始监听考官语音 (⌘⇧L)"

        toggleCaptureProtectionMenuItem.title = "防录屏与屏幕共享隐藏"
        toggleCaptureProtectionMenuItem.state = viewModel.contextStore.settings.excludeFromScreenCapture ? .on : .off
    }

    // MARK: - Setup Helpers

    /// Provides standard Cmd+C/V/X/A/Q responder actions for TextFields in accessory mode.
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 InterviewCue", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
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
    }

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        updateStatusBarIcon(isListening: viewModel.audioService.isListening)
        item.button?.toolTip = "InterviewCue · 面试实时口语提词助手"

        toggleOverlayMenuItem.target = self
        toggleOverlayMenuItem.action = #selector(handleToggleOverlay(_:))

        toggleListeningMenuItem.target = self
        toggleListeningMenuItem.action = #selector(handleToggleListening(_:))

        toggleCaptureProtectionMenuItem.title = "防录屏与屏幕共享隐藏"
        toggleCaptureProtectionMenuItem.target = self
        toggleCaptureProtectionMenuItem.action = #selector(handleToggleCaptureProtection(_:))

        let openSetupItem = NSMenuItem(
            title: "配置公司岗位与个人背景…",
            action: #selector(handleOpenSetup(_:)),
            keyEquivalent: ","
        )
        openSetupItem.target = self

        let warmUpItem = NSMenuItem(
            title: "预热 / 重置本地 Agent",
            action: #selector(handleWarmUpAgent(_:)),
            keyEquivalent: "r"
        )
        warmUpItem.target = self

        let resetScreenCaptureItem = NSMenuItem(
            title: "修复系统录音权限（清理旧授权并重启）",
            action: #selector(handleResetScreenCapturePermission(_:)),
            keyEquivalent: ""
        )
        resetScreenCaptureItem.target = self

        let quitItem = NSMenuItem(
            title: "退出 InterviewCue (⌘Q)",
            action: #selector(handleQuit(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = self

        statusMenu.delegate = self
        statusMenu.addItem(toggleOverlayMenuItem)
        statusMenu.addItem(toggleListeningMenuItem)
        statusMenu.addItem(toggleCaptureProtectionMenuItem)
        statusMenu.addItem(NSMenuItem.separator())
        statusMenu.addItem(openSetupItem)
        statusMenu.addItem(warmUpItem)
        statusMenu.addItem(resetScreenCaptureItem)
        statusMenu.addItem(NSMenuItem.separator())
        statusMenu.addItem(quitItem)

        item.menu = statusMenu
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
            window.title = "InterviewCue · 面试背景与本地 Agent 配置"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 680, height: 560))
            window.isReleasedWhenClosed = false
            window.sharingType = viewModel.contextStore.settings.excludeFromScreenCapture ? .none : .readOnly
            window.center()
            setupWindow = window
        }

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

    @objc private func handleQuit(_ sender: Any?) {
        NSApplication.shared.terminate(nil)
    }
}
