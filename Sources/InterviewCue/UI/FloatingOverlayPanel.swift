import AppKit
import SwiftUI

/// Standard floating non-activating HUD panel positioned near the top-center below the camera.
@MainActor
public final class FloatingOverlayPanel: NSPanel, NSWindowDelegate {
    private static let frameAutosaveName = "InterviewCueFloatingOverlay"

    public var onPanelClosed: (() -> Void)?

    public init<Content: View>(
        contentSize: NSSize = NSSize(width: 560, height: 430),
        excludeFromScreenCapture: Bool = true,
        rootView: Content
    ) {
        super.init(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        configureWindowProperties(contentSize: contentSize, excludeFromScreenCapture: excludeFromScreenCapture)

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        contentView = hostingView

        let autosaveKey = "NSWindow Frame \(Self.frameAutosaveName)"
        let hasSavedFrame = UserDefaults.standard.string(forKey: autosaveKey) != nil
        setFrameAutosaveName(Self.frameAutosaveName)
        if !hasSavedFrame || !isFrameOnVisibleScreen(frame) {
            positionTopCenter(size: contentSize)
        }
        delegate = self
    }

    public override var canBecomeKey: Bool {
        true
    }

    public override var canBecomeMain: Bool {
        false
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        orderOut(nil)
        onPanelClosed?()
        return false
    }

    public func setExcludeFromScreenCapture(_ exclude: Bool) {
        sharingType = exclude ? .none : .readOnly
    }

    private func configureWindowProperties(contentSize: NSSize, excludeFromScreenCapture: Bool) {
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovable = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        setExcludeFromScreenCapture(excludeFromScreenCapture)
        minSize = NSSize(width: 440, height: 320)
        setContentSize(contentSize)

        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
    }

    private func isFrameOnVisibleScreen(_ rect: NSRect) -> Bool {
        NSScreen.screens.contains { $0.visibleFrame.intersects(rect) }
    }

    private func positionTopCenter(size: NSSize) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            center()
            return
        }
        let visible = screen.visibleFrame
        let originX = visible.midX - (size.width / 2.0)
        let originY = visible.maxY - size.height - 14.0
        setFrameOrigin(NSPoint(x: originX, y: max(visible.minY + 12.0, originY)))
    }
}
