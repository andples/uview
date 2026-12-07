import AppKit

/// Draws one image through a CALayer and owns the zoom/pan state, which deliberately survives
/// image changes so same-sized images can be compared in place.
final class CanvasView: NSView {
    weak var viewer: Viewer?
    var pixelArt = PixelArt.auto { didSet { layoutImage() } }

    /// 1 = fitted to the window.
    private(set) var zoom: CGFloat = 1
    /// The image point at the middle of the view, in 0...1 image coordinates.
    private var center = CGPoint(x: 0.5, y: 0.5)
    private(set) var decoded: Decoded?
    private let imageLayer = CALayer()
    private let messageLayer = CATextLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.masksToBounds = true
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(imageLayer)
        messageLayer.fontSize = 13
        messageLayer.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        messageLayer.alignmentMode = .center
        messageLayer.isHidden = true
        layer?.addSublayer(messageLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: Content

    func show(_ d: Decoded, keepView: Bool) {
        decoded = d
        if !keepView { resetView() }
        messageLayer.isHidden = true
        imageLayer.contents = d.image
        layoutImage()
    }

    func showMessage(_ text: String, color: NSColor) {
        decoded = nil
        imageLayer.contents = nil
        messageLayer.string = text
        messageLayer.foregroundColor = color.cgColor
        messageLayer.contentsScale = window?.backingScaleFactor ?? 2
        messageLayer.isHidden = false
        layoutImage()
    }

    func clear() {
        decoded = nil
        imageLayer.contents = nil
        messageLayer.isHidden = true
        resetView()
    }

    func resetView() {
        zoom = 1
        center = CGPoint(x: 0.5, y: 0.5)
    }

    // MARK: Geometry

    private var backing: CGFloat { window?.backingScaleFactor ?? 2 }

    /// Points per image pixel when fitted.
    private var fitScale: CGFloat {
        guard let n = decoded?.nativeSize, n.width > 0, n.height > 0 else { return 1 }
        return min(bounds.width / n.width, bounds.height / n.height)
    }

    /// The zoom at which one image pixel is one screen pixel.
    private var actualZoom: CGFloat { 1 / (backing * fitScale) }

    /// Screen pixels per image pixel right now.
    var pixelScale: CGFloat { fitScale * zoom * backing }

    /// True when the view shows more detail than the screen-sized decode holds.
    var needsFull: Bool {
        guard let d = decoded, !d.isFull else { return false }
        return pixelScale * d.nativeSize.width / CGFloat(d.image.width) > 1.01
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutImage()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layoutImage()
    }

    func layoutImage() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        messageLayer.frame = CGRect(x: 0, y: bounds.midY - 10, width: bounds.width, height: 20)
        guard let d = decoded else { return }
        let n = d.nativeSize
        let s = fitScale * zoom
        let size = CGSize(width: n.width * s, height: n.height * s)

        // An axis that fits stays centred; otherwise the image may not be dragged off its edge.
        func clamp(_ c: CGFloat, _ image: CGFloat, _ view: CGFloat) -> CGFloat {
            guard image > view else { return 0.5 }
            let half = view / 2 / image
            return min(max(c, half), 1 - half)
        }
        center.x = clamp(center.x, size.width, bounds.width)
        center.y = clamp(center.y, size.height, bounds.height)

        let b = backing
        let x = ((bounds.midX - center.x * size.width) * b).rounded() / b
        let y = ((bounds.midY - center.y * size.height) * b).rounded() / b
        imageLayer.frame = CGRect(x: x, y: y, width: size.width, height: size.height)

        let px = s * b
        let crisp: Bool
        switch pixelArt {
        case .on: crisp = true
        case .off: crisp = false
        // Small images blown up are almost always pixel art; so is anything at 4x and beyond.
        case .auto: crisp = px > 1 && (max(n.width, n.height) <= 1024 || px >= 4)
        }
        imageLayer.magnificationFilter = crisp ? .nearest : .linear
        let perDecodedPixel = px * n.width / CGFloat(d.image.width)
        imageLayer.minificationFilter = perDecodedPixel < 0.5 ? .trilinear : .linear

        viewer?.canvasDidLayout()
    }

    // MARK: Zoom and pan

    func setZoom(_ newZoom: CGFloat, at point: CGPoint? = nil) {
        guard let n = decoded?.nativeSize else { return }
        let p = point ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let maxZoom = max(8, 64 * actualZoom)
        let z = min(max(newZoom, 0.1), maxZoom)
        // Keep the image point under the cursor where it is.
        let old = CGSize(width: n.width * fitScale * zoom, height: n.height * fitScale * zoom)
        let anchor = CGPoint(x: center.x + (p.x - bounds.midX) / old.width,
                             y: center.y + (p.y - bounds.midY) / old.height)
        zoom = z
        let new = CGSize(width: n.width * fitScale * z, height: n.height * fitScale * z)
        center = CGPoint(x: anchor.x - (p.x - bounds.midX) / new.width,
                         y: anchor.y - (p.y - bounds.midY) / new.height)
        layoutImage()
    }

    func zoom(by factor: CGFloat, at point: CGPoint? = nil) { setZoom(zoom * factor, at: point) }
    func fit() { resetView(); layoutImage() }
    func actual(at point: CGPoint? = nil) { setZoom(actualZoom, at: point) }

    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        let dy = event.scrollingDeltaY
        guard dy != 0 else { return }
        let step = event.hasPreciseScrollingDeltas ? dy * 0.01 : max(-3, min(3, dy)) * 0.1
        zoom(by: exp(step), at: convert(event.locationInWindow, from: nil))
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard event.clickCount == 2 else { return }
        if abs(zoom - 1) < 0.001 { actual(at: convert(event.locationInWindow, from: nil)) } else { fit() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let n = decoded?.nativeSize else { return }
        let s = fitScale * zoom
        center.x -= event.deltaX / (n.width * s)
        center.y += event.deltaY / (n.height * s)
        layoutImage()
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        if viewer?.handleKey(event) != true { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard !event.modifierFlags.intersection([.command, .control]).isEmpty else { return false }
        return viewer?.handleKey(event) ?? false
    }
}
