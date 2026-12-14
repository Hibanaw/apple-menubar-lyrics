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
    /// Gap between the menu bar and the top of the glass.
    private static let gap: CGFloat = 6
    /// Transparent room around the glass for its shadow. Little on top: the shadow falls
    /// below the glass, and the window must not cover the menu bar (or the status item's clicks).
    private static let shadowMargin = NSEdgeInsets(top: 4, left: 36, bottom: 44, right: 36)

    private let glass = NSGlassEffectView()
    private let container = ShadowContainerView(cornerRadius: GlassPopoverPanel.cornerRadius, margin: GlassPopoverPanel.shadowMargin)
    /// Made on each open and released on close, so the SwiftUI graph (lyrics, timelines)
    /// doesn't keep updating in the background, and each open sizes itself like the first.
    private var hostingView: ResizingHostingView?
    private let makeContent: () -> AnyView
    private var anchor: NSPoint = .zero
    private var screenFrame: NSRect = .zero
    private var monitors: [Any] = []
    private var activationObserver: NSObjectProtocol?

    /// Called after the panel has closed, however it was closed.
    var onClose: (() -> Void)?
    /// Window of the status item, whose clicks toggle the panel instead of closing it.
    weak var statusItemWindow: NSWindow?

    init(content: @escaping () -> some View) {
        makeContent = { AnyView(content()) }
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 326, height: 300),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isOpaque = false
        backgroundColor = .clear
        // The window's own shadow follows the window's rectangle (the glass is composited by
        // the system, outside the window's alpha), so the container draws a rounded one instead.
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none

        glass.style = .regular
        glass.cornerRadius = Self.cornerRadius
        glass.frame = container.bounds.inset(by: Self.shadowMargin)
        glass.autoresizingMask = [.width, .height]
        container.addSubview(glass)
        contentView = container
    }

    override var canBecomeKey: Bool { true }

    var isShown: Bool { isVisible }

    func show(below button: NSStatusBarButton) {
        guard let buttonWindow = button.window else { return }
        let buttonRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        anchor = NSPoint(x: buttonRect.midX, y: buttonRect.minY - Self.gap)
        screenFrame = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        statusItemWindow = buttonWindow

        let hostingView = ResizingHostingView(rootView: makeContent())
        hostingView.sizingOptions = [.intrinsicContentSize]
        hostingView.onSizeChange = { [weak self] in
            self?.fitToContent()
        }
        glass.contentView = hostingView
        self.hostingView = hostingView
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
                guard let self else { return }
                self.orderOut(nil)
                self.glass.contentView = nil
                self.hostingView = nil
                self.onClose?()
            }
        })
    }

    override func cancelOperation(_ sender: Any?) {
        dismiss()
    }

    // MARK: - Layout

    /// Sizes the panel to its content, the glass centered under the status item and kept on
    /// screen, with the shadow margin around it.
    private func fitToContent() {
        guard let size = hostingView?.fittingSize, size.width > 0, size.height > 0 else { return }
        var origin = NSPoint(x: round(anchor.x - size.width / 2), y: round(anchor.y - size.height))
        if !screenFrame.isEmpty {
            origin.x = min(max(origin.x, screenFrame.minX + 8), screenFrame.maxX - size.width - 8)
        }
        let glassFrame = NSRect(origin: origin, size: size)
        let m = Self.shadowMargin
        let frame = NSRect(
            x: glassFrame.minX - m.left,
            y: glassFrame.minY - m.bottom,
            width: glassFrame.width + m.left + m.right,
            height: glassFrame.height + m.top + m.bottom
        )
        if frame != self.frame {
            setFrame(frame, display: true)
        }
    }

    /// Whether a click in this window landed on the glass, not in the shadow around it.
    private func isOnGlass(_ event: NSEvent) -> Bool {
        glass.bounds.contains(glass.convert(event.locationInWindow, from: nil))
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
                if event.window === self {
                    if !self.isOnGlass(event) {
                        self.dismiss()
                    }
                } else if event.window !== self.statusItemWindow {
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

/// Draws the panel's shadow around the glass: rounded like it, soft and slightly lower, as on
/// the system's menu bar panels. Masked to outside the glass, so it doesn't tint the glass.
@available(macOS 26.0, *)
private final class ShadowContainerView: NSView {
    private let cornerRadius: CGFloat
    private let margin: NSEdgeInsets
    private let ambient = CALayer()
    private let key = CALayer()
    private let outsideMask = CAShapeLayer()

    init(cornerRadius: CGFloat, margin: NSEdgeInsets) {
        self.cornerRadius = cornerRadius
        self.margin = margin
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 380))
        wantsLayer = true
        let shadows = CALayer()
        for (layer, opacity, radius, offset) in [(ambient, Float(0.12), CGFloat(3), CGFloat(-1)),
                                                 (key, Float(0.22), CGFloat(18), CGFloat(-10))] {
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = opacity
            layer.shadowRadius = radius
            layer.shadowOffset = CGSize(width: 0, height: offset)
            shadows.addSublayer(layer)
        }
        outsideMask.fillRule = .evenOdd
        shadows.mask = outsideMask
        layer?.addSublayer(shadows)
        self.shadows = shadows
    }

    private var shadows: CALayer?

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let glassRect = bounds.inset(by: margin)
        let shape = CGPath(roundedRect: glassRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        shadows?.frame = bounds
        for layer in [ambient, key] {
            layer.frame = bounds
            layer.shadowPath = shape
        }
        let mask = CGMutablePath()
        mask.addRect(bounds)
        mask.addPath(shape)
        outsideMask.frame = bounds
        outsideMask.path = mask
        CATransaction.commit()
    }
}

private extension NSRect {
    /// Insets in an unflipped view: `top` from the max-Y edge.
    func inset(by insets: NSEdgeInsets) -> NSRect {
        NSRect(
            x: minX + insets.left,
            y: minY + insets.bottom,
            width: max(0, width - insets.left - insets.right),
            height: max(0, height - insets.top - insets.bottom)
        )
    }
}
