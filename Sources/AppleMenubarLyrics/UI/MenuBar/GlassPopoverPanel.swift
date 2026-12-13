import AppKit
import SwiftUI

/// A Liquid Glass panel that opens under the status item, used instead of `NSPopover` on
/// macOS 26 and later: `NSPopover` draws its own opaque chrome, so its content cannot be glass.
///
/// Behaves like a transient popover: it closes on a click outside it, on Esc, or when another
/// app becomes active, and follows its content's height while open.
@available(macOS 26.0, *)
@MainActor
final class GlassPopoverPanel: NSPanel {
    /// Corner radius of the glass; concentric with the 12 pt cards inset 14 pt inside it.
    private static let cornerRadius: CGFloat = 26
    /// Gap between the menu bar and the top of the panel.
    private static let gap: CGFloat = 6

    private let hostingView: ResizingHostingView
    private var anchor: NSPoint = .zero
    private var screenFrame: NSRect = .zero
    private var monitors: [Any] = []
    private var activationObserver: NSObjectProtocol?

    /// Called after the panel has closed, however it was closed.
    var onClose: (() -> Void)?
    /// Window of the status item, whose clicks toggle the panel instead of closing it.
    weak var statusItemWindow: NSWindow?

    init(rootView: some View) {
        hostingView = ResizingHostingView(rootView: AnyView(rootView))
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 326, height: 300),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isOpaque = false
        backgroundColor = .clear
        // The glass draws its own edge and depth; a window shadow would be the window's
        // rectangle, since the glass is composited by the system outside the window's alpha.
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none

        let glass = NSGlassEffectView()
        glass.style = .regular
        glass.cornerRadius = Self.cornerRadius
        glass.contentView = hostingView
        contentView = glass

        hostingView.sizingOptions = [.intrinsicContentSize]
        hostingView.onSizeChange = { [weak self] in
            self?.fitToContent()
        }
    }

    override var canBecomeKey: Bool { true }

    var isShown: Bool { isVisible }

    func show(below button: NSStatusBarButton) {
        guard let buttonWindow = button.window else { return }
        let buttonRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        anchor = NSPoint(x: buttonRect.midX, y: buttonRect.minY - Self.gap)
        screenFrame = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        statusItemWindow = buttonWindow
        fitToContent()

        alphaValue = 0
        makeKeyAndOrderFront(nil)
        // Don't park keyboard focus (and its ring) on the first button.
        makeFirstResponder(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            animator().alphaValue = 1
        }
        installMonitors()
    }

    func dismiss() {
        guard isVisible else { return }
        removeMonitors()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                self?.orderOut(nil)
                self?.onClose?()
            }
        })
    }

    override func cancelOperation(_ sender: Any?) {
        dismiss()
    }

    // MARK: - Layout

    /// Sizes the panel to its content, centered under the status item and kept on screen.
    private func fitToContent() {
        let size = hostingView.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        var origin = NSPoint(x: round(anchor.x - size.width / 2), y: round(anchor.y - size.height))
        if !screenFrame.isEmpty {
            origin.x = min(max(origin.x, screenFrame.minX + 8), screenFrame.maxX - size.width - 8)
        }
        let frame = NSRect(origin: origin, size: size)
        if frame != self.frame {
            setFrame(frame, display: true)
        }

    }

    // MARK: - Closing like a transient popover

    private func installMonitors() {
        removeMonitors()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Clicks on the status item toggle the panel through its action.
                if event.window !== self, event.window !== self.statusItemWindow {
                    self.dismiss()
                }
            }
            return event
        }) {
            monitors.append(local)
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        activationObserver = nil
    }
}

/// Reports when the SwiftUI content changes size, so the panel can follow it.
@available(macOS 26.0, *)
private final class ResizingHostingView: NSHostingView<AnyView> {
    var onSizeChange: (() -> Void)?
    private var pending = false

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            self?.pending = false
            self?.onSizeChange?()
        }
    }
}
