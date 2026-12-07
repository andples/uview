import AppKit

/// A 32pt icon button that brightens under the pointer.
final class IconButton: NSView {
    var onClick: (() -> Void)?
    private let icon = NSImageView()
    private var hovering = false { didSet { restyle() } }

    init(symbol: String, tip: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(cfg)
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        toolTip = tip
        setAccessibilityLabel(tip)
        setAccessibilityRole(.button)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 32), heightAnchor.constraint(equalToConstant: 32),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        restyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func restyle() {
        icon.contentTintColor = NSColor.white.withAlphaComponent(hovering ? 1 : 0.72)
        layer?.backgroundColor = NSColor.white.withAlphaComponent(hovering ? 0.16 : 0).cgColor
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

/// A dark translucent capsule holding a row of buttons, invisible until its edge is hovered.
final class ControlPill: NSView {
    let stack = NSStackView()
    private var hide: DispatchWorkItem?
    private(set) var shown = false

    init(_ views: [NSView]) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        alphaValue = 0
        translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        views.forEach(stack.addArrangedSubview)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Fully faded controls must not swallow clicks meant for the image.
    override func hitTest(_ point: NSPoint) -> NSView? { shown ? super.hitTest(point) : nil }

    func setShown(_ on: Bool, fade: TimeInterval, linger: TimeInterval = 0.45) {
        hide?.cancel()
        hide = nil
        if on {
            guard !shown else { return }
            shown = true
            animate(to: 1, fade)
        } else if shown {
            let work = DispatchWorkItem { [weak self] in
                self?.shown = false
                self?.animate(to: 0, fade)
            }
            hide = work
            DispatchQueue.main.asyncAfter(deadline: .now() + linger, execute: work)
        }
    }

    private func animate(to alpha: CGFloat, _ duration: TimeInterval) {
        guard duration > 0 else { alphaValue = alpha; return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = alpha
        }
    }
}

/// The hover controls: previous/next on the side edges, close at the top right, zoom and
/// position at the bottom. Each group appears only while the pointer is near its edge.
final class Controls {
    var fade: TimeInterval = 0.15
    private let prev, next, top, bottom: ControlPill
    private let info = NSTextField(labelWithString: "")
    private unowned let root: NSView
    private let reach: CGFloat = 96

    init(root: NSView, perform: @escaping (Action) -> Void) {
        self.root = root
        func button(_ symbol: String, _ tip: String, _ action: Action) -> IconButton {
            let b = IconButton(symbol: symbol, tip: tip)
            b.onClick = { perform(action) }
            return b
        }
        info.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        info.textColor = NSColor.white.withAlphaComponent(0.86)
        info.lineBreakMode = .byTruncatingMiddle
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let pad = { () -> NSView in
            let v = NSView()
            v.widthAnchor.constraint(equalToConstant: 6).isActive = true
            return v
        }

        prev = ControlPill([button("chevron.left", "Previous", .prev)])
        next = ControlPill([button("chevron.right", "Next", .next)])
        top = ControlPill([button("slider.horizontal.3", "Settings", .settings),
                           button("xmark", "Close", .close)])
        bottom = ControlPill([
            button("minus", "Zoom out", .zoomOut), button("plus", "Zoom in", .zoomIn),
            button("arrow.up.left.and.arrow.down.right", "Fit", .fit),
            button("1.magnifyingglass", "100%", .actual), pad(), info, pad(),
        ])
        [prev, next, top, bottom].forEach(root.addSubview)
        NSLayoutConstraint.activate([
            prev.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            prev.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            next.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            next.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            top.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            top.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            bottom.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            bottom.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -160),
        ])
    }

    func setInfo(_ text: String) { info.stringValue = text }

    /// `point` is in root coordinates; nil means the pointer left the window.
    func pointer(at point: CGPoint?) {
        guard !held else { return }
        let b = root.bounds
        let p = point.flatMap { b.contains($0) ? $0 : nil }
        prev.setShown(p.map { $0.x < reach } ?? false, fade: fade)
        next.setShown(p.map { $0.x > b.maxX - reach && $0.y < b.maxY - reach } ?? false, fade: fade)
        top.setShown(p.map { $0.y > b.maxY - reach && $0.x > b.maxX - 3 * reach } ?? false, fade: fade)
        bottom.setShown(p.map { $0.y < reach } ?? false, fade: fade)
    }

    /// Set by snapshots, which need the controls to stay up without a pointer.
    private var held = false

    func showAll() {
        held = true
        [prev, next, top, bottom].forEach { $0.setShown(true, fade: 0) }
    }
}
