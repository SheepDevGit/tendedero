import AppKit

/// A small black popup that comes down from the camera notch. Clicking it
/// undoes the removal; it never takes the keyboard from the app being used.
@MainActor
final class NotchUndoPopup {
    private var panel: NotchPanel?
    private var body: NotchBody?
    private var timer: Timer?
    private var generation = 0
    private var onUndo: (() -> Void)?
    private var onExpire: (() -> Void)?
    private var expanded = NSRect.zero
    private var collapsed = NSRect.zero

    static let duration: TimeInterval = 4

    func show(items: [Pegged], undo: @escaping () -> Void, expire: @escaping () -> Void) {
        guard let first = items.last,
              let screen = Self.screen() else {
            expire()
            return
        }
        let reusing = panel != nil
        timer?.invalidate()
        generation += 1
        onUndo = undo
        onExpire = expire

        let left = screen.auxiliaryTopLeftArea ?? .zero
        let right = screen.auxiliaryTopRightArea ?? .zero
        let hasNotch = screen.safeAreaInsets.top > 0 && !left.isEmpty && !right.isEmpty
        let notchWidth = hasNotch ? max(0, screen.frame.width - left.width - right.width) : 180
        let notchHeight = hasNotch ? screen.safeAreaInsets.top : 0
        let center = hasNotch ? screen.frame.minX + left.width + notchWidth / 2 : screen.frame.midX

        let width = min(screen.frame.width, max(350, notchWidth + 40))
        let contentHeight: CGFloat = 56
        let topInset: CGFloat = hasNotch ? 0 : 6
        let height = notchHeight + contentHeight + topInset
        let frame = NSRect(x: (center - width / 2).rounded(), y: screen.frame.maxY - height,
                           width: width, height: height)

        expanded = NSRect(x: 0, y: topInset, width: width, height: notchHeight + contentHeight)
        collapsed = hasNotch
            ? NSRect(x: (width - notchWidth) / 2, y: 0, width: notchWidth, height: max(1, notchHeight))
            : NSRect(x: (width - notchWidth) / 2, y: -contentHeight, width: notchWidth, height: contentHeight)

        let container: NotchContainer
        if let panel, let existing = panel.contentView as? NotchContainer, panel.frame == frame {
            container = existing
        } else {
            panel?.orderOut(nil)
            let p = NotchPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            p.hidesOnDeactivate = false
            p.isMovable = false
            p.isReleasedWhenClosed = false
            p.animationBehavior = .none
            p.becomesKeyOnlyIfNeeded = true
            container = NotchContainer(frame: NSRect(origin: .zero, size: frame.size))
            container.wantsLayer = true
            container.layer?.masksToBounds = true
            p.contentView = container
            p.setFrame(frame, display: false)
            panel = p

            let b = NotchBody(frame: collapsed)
            b.wantsLayer = true
            b.layer?.masksToBounds = true
            container.addSubview(b)
            body = b
        }
        guard let panel, let body else { return }
        body.attached = hasNotch
        body.needsDisplay = true

        body.subviews.forEach { $0.removeFromSuperview() }
        // Bottom-anchored content stays inside the body as it grows.
        let content = NSView(frame: NSRect(x: (body.bounds.width - width) / 2, y: 0,
                                          width: width, height: contentHeight))
        content.autoresizingMask = []
        body.content = content
        body.contentWidth = width
        body.addSubview(content)

        let image = NSImageView(frame: NSRect(x: 14, y: 10, width: 36, height: 36))
        image.image = first.thumb
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.layer?.cornerRadius = 6
        image.layer?.masksToBounds = true
        content.addSubview(image)

        let title = NSTextField(labelWithString: items.count == 1
            ? L("Removed from line, click to undo")
            : String(format: L("%d items removed, click to undo"), items.count))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .white
        title.lineBreakMode = .byTruncatingTail
        title.frame = NSRect(x: 60, y: 28, width: width - 74, height: 18)
        content.addSubview(title)

        let detail = NSTextField(labelWithString: Self.preview(first.url))
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = NSColor.white.withAlphaComponent(0.65)
        detail.lineBreakMode = .byTruncatingTail
        detail.frame = NSRect(x: 60, y: 10, width: width - 74, height: 15)
        content.addSubview(detail)
        body.layoutContent()

        container.onClick = { [weak self] in self?.undo() }
        container.setAccessibilityElement(true)
        container.setAccessibilityRole(.button)
        container.setAccessibilityLabel(title.stringValue)
        container.setAccessibilityHelp(detail.stringValue)

        if !reusing { content.alphaValue = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0 }
        panel.orderFrontRegardless()
        animate(body, to: expanded, duration: 0.32)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            content.animator().alphaValue = 1
        }

        let current = generation
        let t = Timer(timeInterval: Self.duration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == current else { return }
                self.dismiss()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Close at once and finish the removal, as when the app quits.
    func finishNow() {
        guard onExpire != nil else { close(); return }
        let expire = onExpire
        close()
        expire?()
    }

    func undo() {
        guard let undo = onUndo else { return }
        close()
        undo()
    }

    /// Hide without calling either action; the caller handles the items.
    func close() {
        generation += 1
        timer?.invalidate()
        timer = nil
        onUndo = nil
        onExpire = nil
        panel?.orderOut(nil)
        panel = nil
        body = nil
    }

    private func dismiss() {
        guard let body, panel != nil else { finishNow(); return }
        let current = generation
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = reduced ? 0 : 0.26
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            body.animator().frame = collapsed
            body.content?.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current else { return }
                self.finishNow()
            }
        })
    }

    private func animate(_ body: NotchBody, to frame: NSRect, duration: TimeInterval) {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = reduced ? 0 : duration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.3, 1)
            body.animator().frame = frame
        })
    }

    private static func screen() -> NSScreen? {
        let screens = NSScreen.screens
        let notched = screens.filter { $0.safeAreaInsets.top > 0 }
        if let builtIn = notched.first(where: {
            guard let number = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayIsBuiltin(number.uint32Value) != 0
        }) { return builtIn }
        return notched.first ?? screens.first ?? NSScreen.main
    }

    private static func preview(_ url: URL) -> String {
        if FileClip.contains(url) { return FileClip.name(url) }
        if isText(url), let note = Note.cached(url) {
            let text = [note.title, note.body].filter { !$0.isEmpty }.joined(separator: " ")
            return String(text.prefix(160)).components(separatedBy: .newlines).joined(separator: " ")
        }
        return L("Image")
    }
}

private final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class NotchContainer: NSView {
    var onClick: (() -> Void)?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard let body = subviews.first, body.frame.contains(local) else { return nil }
        return self
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if let body = subviews.first, body.frame.contains(local) { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

private final class NotchBody: NSView {
    var attached = true
    weak var content: NSView?
    var contentWidth: CGFloat = 0

    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutContent()
        needsDisplay = true
    }

    func layoutContent() {
        guard let content else { return }
        content.setFrameOrigin(NSPoint(x: (bounds.width - contentWidth) / 2,
                                       y: bounds.height - content.frame.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds
        let radius = min(20, r.height / 2, r.width / 2)
        NSColor.black.setFill()
        if !attached {
            NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            return
        }
        // Square at the top so it joins the notch; rounded below.
        let path = NSBezierPath()
        path.move(to: NSPoint(x: r.minX, y: r.minY))
        path.line(to: NSPoint(x: r.maxX, y: r.minY))
        path.line(to: NSPoint(x: r.maxX, y: r.maxY - radius))
        path.curve(to: NSPoint(x: r.maxX - radius, y: r.maxY),
                   controlPoint1: NSPoint(x: r.maxX, y: r.maxY),
                   controlPoint2: NSPoint(x: r.maxX, y: r.maxY))
        path.line(to: NSPoint(x: r.minX + radius, y: r.maxY))
        path.curve(to: NSPoint(x: r.minX, y: r.maxY - radius),
                   controlPoint1: NSPoint(x: r.minX, y: r.maxY),
                   controlPoint2: NSPoint(x: r.minX, y: r.maxY))
        path.close()
        path.fill()
    }
}
