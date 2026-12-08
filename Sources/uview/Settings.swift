import AppKit

private enum Ink {
    static func hex(_ s: String) -> NSColor { RGBA(hex: s)!.nsColor }
    static let raised = hex("#1b222c"), panel = hex("#151b23"), line = hex("#30363d")
    static let fg = hex("#e6edf3"), muted = hex("#9198a1"), accent = hex("#4493f8")
}

private func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular,
                   color: NSColor = Ink.fg) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    l.font = .monospacedDigitSystemFont(ofSize: size, weight: weight)
    l.textColor = color
    return l
}

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A flat clickable text chip used for segments and stepper buttons.
private final class Chip: FlippedView {
    var onClick: (() -> Void)?
    var selected = false { didSet { restyle() } }
    private let text: NSTextField

    init(_ title: String, size: CGFloat = 12.5) {
        text = label(title, size: size)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        text.alignment = .center
        addSubview(text)
        restyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = text.intrinsicContentSize.height
        text.frame = CGRect(x: 0, y: ((bounds.height - h) / 2).rounded(), width: bounds.width, height: h)
    }

    private func restyle() {
        layer?.backgroundColor = (selected ? Ink.line : .clear).cgColor
        text.textColor = selected ? Ink.fg : Ink.muted
        text.font = .systemFont(ofSize: text.font!.pointSize, weight: selected ? .medium : .regular)
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
}

/// One setting: knows how to show its value and how to step it left or right.
private struct Row {
    let name: String
    let key: String
    /// Segment titles, or nil for a − value + stepper.
    let options: [String]?
    let display: (Config) -> String
    /// The TOML literal after moving `delta` steps (or picking segment `delta` when `pick`).
    let change: (Config, Int, Bool) -> String?
}

/// The whole settings UI: one card over the image. Every change is written to the config
/// file, which is the single source of truth, and applies behind the card straight away.
final class SettingsOverlay: FlippedView, NSTextFieldDelegate {
    private unowned let viewer: Viewer
    private let card = FlippedView()
    private var rowViews: [FlippedView] = []
    private var valueViews: [[Chip]] = []
    private var valueLabels: [NSTextField?] = []
    private let hexField = NSTextField()
    private var selected = 0 { didSet { restyle() } }

    private let rows: [Row] = [
        Row(name: "Background", key: "background", options: nil,
            display: { $0.background.hex }, change: { _, _, _ in nil }),
        Row(name: "Margin", key: "margin", options: nil,
            display: { "\(Int($0.margin)) px" },
            change: { c, d, _ in "\(min(400, max(0, Int(c.margin) + d * 4)))" }),
        Row(name: "Keep zoom", key: "persist_zoom", options: ["On", "Off"],
            display: { $0.persistZoom ? "On" : "Off" },
            change: { c, d, pick in pick ? (d == 0 ? "true" : "false") : (d < 0 ? "true" : "false") }),
        Row(name: "Pixel art", key: "pixel_art", options: ["Auto", "On", "Off"],
            display: { $0.pixelArt.rawValue.capitalized },
            change: { c, d, pick in
                let all = PixelArt.allCases
                let i = pick ? d : min(all.count - 1, max(0, all.firstIndex(of: c.pixelArt)! + d))
                return "\"\(all[i].rawValue)\""
            }),
        Row(name: "Fade", key: "controls_fade_ms", options: nil,
            display: { "\($0.controlsFadeMs) ms" },
            change: { c, d, _ in "\(min(1000, max(0, c.controlsFadeMs + d * 50)))" }),
        Row(name: "Prefetch", key: "prefetch", options: nil,
            display: { "\($0.prefetch)" },
            change: { c, d, _ in "\(min(8, max(0, c.prefetch + d)))" }),
    ]

    private let cardWidth: CGFloat = 420, rowHeight: CGFloat = 42

    init(viewer: Viewer) {
        self.viewer = viewer
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.32).cgColor
        autoresizingMask = [.width, .height]

        card.wantsLayer = true
        card.layer?.cornerRadius = 14
        card.layer?.cornerCurve = .continuous
        card.layer?.backgroundColor = Ink.raised.cgColor
        card.layer?.borderWidth = 1
        card.layer?.borderColor = Ink.line.cgColor
        addSubview(card)
        build()
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        let title = label("Settings", weight: .semibold)
        title.frame.origin = CGPoint(x: 18, y: 14)
        title.sizeToFit()
        card.addSubview(title)
        var y: CGFloat = 40
        for (i, row) in rows.enumerated() {
            let v = FlippedView(frame: CGRect(x: 10, y: y, width: cardWidth - 20, height: rowHeight))
            v.wantsLayer = true
            v.layer?.cornerRadius = 9
            let name = label(row.name, color: Ink.muted)
            name.sizeToFit()
            name.frame.origin = CGPoint(x: 10, y: ((rowHeight - name.frame.height) / 2).rounded())
            v.addSubview(name)

            let right = v.bounds.width - 6
            var chips: [Chip] = []
            var value: NSTextField?
            if let options = row.options {
                let w: CGFloat = 62
                let seg = FlippedView(frame: CGRect(
                    x: right - CGFloat(options.count) * (w + 2) - 2, y: 6,
                    width: CGFloat(options.count) * (w + 2) + 2, height: 30))
                seg.wantsLayer = true
                seg.layer?.cornerRadius = 8
                seg.layer?.backgroundColor = Ink.panel.cgColor
                seg.layer?.borderWidth = 1
                seg.layer?.borderColor = Ink.line.cgColor
                for (j, title) in options.enumerated() {
                    let chip = Chip(title)
                    chip.frame = CGRect(x: 2 + CGFloat(j) * (w + 2), y: 2, width: w, height: 26)
                    chip.onClick = { [weak self] in self?.selected = i; self?.change(i, j, pick: true) }
                    seg.addSubview(chip)
                    chips.append(chip)
                }
                v.addSubview(seg)
            } else if row.key == "background" {
                hexField.frame = CGRect(x: right - 110, y: 11, width: 110, height: 20)
                hexField.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
                hexField.textColor = Ink.fg
                hexField.isBordered = false
                hexField.isBezeled = false
                hexField.drawsBackground = false
                hexField.focusRingType = .none
                hexField.wantsLayer = true
                hexField.layer?.cornerRadius = 6
                hexField.layer?.backgroundColor = Ink.panel.cgColor
                hexField.layer?.borderWidth = 1
                hexField.layer?.borderColor = Ink.line.cgColor
                hexField.alignment = .center
                hexField.delegate = self
                v.addSubview(hexField)
            } else {
                let minus = Chip("−", size: 15), plus = Chip("+", size: 15)
                plus.frame = CGRect(x: right - 34, y: 8, width: 34, height: 26)
                minus.frame = CGRect(x: right - 34 - 72 - 34, y: 8, width: 34, height: 26)
                minus.onClick = { [weak self] in self?.selected = i; self?.change(i, -1) }
                plus.onClick = { [weak self] in self?.selected = i; self?.change(i, 1) }
                let l = label("")
                l.alignment = .center
                l.frame = CGRect(x: right - 34 - 72, y: 12, width: 72, height: 18)
                value = l
                v.addSubview(minus); v.addSubview(plus); v.addSubview(l)
            }
            card.addSubview(v)
            rowViews.append(v)
            valueViews.append(chips)
            valueLabels.append(value)
            y += rowHeight
        }

        y += 8
        let rule = NSView(frame: CGRect(x: 18, y: y, width: cardWidth - 36, height: 1))
        rule.wantsLayer = true
        rule.layer?.backgroundColor = Ink.line.cgColor
        card.addSubview(rule)
        y += 11
        let keys = label("↑ ↓ choose    ← → change    esc done", size: 11.5, color: Ink.muted)
        keys.sizeToFit()
        keys.frame.origin = CGPoint(x: 18, y: y)
        card.addSubview(keys)
        let file = NSButton(title: "Edit config.toml", target: self, action: #selector(openFile))
        file.isBordered = false
        file.attributedTitle = NSAttributedString(string: "Edit config.toml", attributes: [
            .foregroundColor: Ink.accent, .font: NSFont.systemFont(ofSize: 11.5),
        ])
        file.sizeToFit()
        file.frame.origin = CGPoint(x: cardWidth - 18 - file.frame.width, y: y - 1)
        file.toolTip = "Keys are remapped in the file"
        card.addSubview(file)
        card.frame.size = CGSize(width: cardWidth, height: y + 28)
    }

    override func layout() {
        super.layout()
        card.frame.origin = CGPoint(x: ((bounds.width - card.frame.width) / 2).rounded(),
                                    y: ((bounds.height - card.frame.height) / 2).rounded())
    }

    func refresh() {
        let c = viewer.config
        for (i, row) in rows.enumerated() {
            let shown = row.display(c)
            valueLabels[i]?.stringValue = shown
            for chip in valueViews[i] { chip.selected = false }
            if let options = row.options, let j = options.firstIndex(of: shown) { valueViews[i][j].selected = true }
        }
        if hexField.currentEditor() == nil { hexField.stringValue = c.background.hex }
        restyle()
    }

    private func restyle() {
        for (i, v) in rowViews.enumerated() {
            v.layer?.backgroundColor = (i == selected ? Ink.panel : .clear).cgColor
        }
    }

    private func change(_ i: Int, _ delta: Int, pick: Bool = false) {
        if rows[i].key == "background" {
            window?.makeFirstResponder(hexField)
        } else if let literal = rows[i].change(viewer.config, delta, pick) {
            viewer.writeSetting(rows[i].key, literal)
        }
    }

    @objc private func openFile() {
        NSWorkspace.shared.open(ConfigFile.url)
    }

    // MARK: Hex field

    /// Set while the card fades out, so ending an edit doesn't pull focus back to it.
    var closing = false

    func controlTextDidEndEditing(_ obj: Notification) {
        let text = hexField.stringValue.trimmingCharacters(in: .whitespaces)
        if let c = RGBA(hex: text) { viewer.writeSetting("background", "\"\(c.hex)\"") }
        hexField.stringValue = viewer.config.background.hex
        if !closing { window?.makeFirstResponder(self) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        hexField.abortEditing()
        hexField.stringValue = viewer.config.background.hex
        window?.makeFirstResponder(self)
        return true
    }

    // MARK: Keys and mouse

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard let chord = KeyChord(event: event) else { return }
        if chord.cmd || chord.ctrl { _ = viewer.handleKey(event); return }
        switch chord.key {
        case "up", "k": selected = (selected + rows.count - 1) % rows.count
        case "down", "j", "tab": selected = (selected + 1) % rows.count
        case "left", "h", "-": change(selected, -1)
        case "right", "l", "+", "=": change(selected, 1)
        case "enter" where rows[selected].key == "background", "space" where rows[selected].key == "background":
            change(selected, 0)
        case "esc", "q", "enter", ",": viewer.toggleSettings()
        default:
            // Digits pick a segment directly, as in Peek.
            if let n = Int(chord.key), let options = rows[selected].options, (1...options.count).contains(n) {
                change(selected, n - 1, pick: true)
            }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard card.frame.contains(p) else { viewer.toggleSettings(); return }
        let inCard = card.convert(event.locationInWindow, from: nil)
        if let i = rowViews.firstIndex(where: { $0.frame.contains(inCard) }) { selected = i }
        window?.makeFirstResponder(self)
    }

    // The image underneath must not zoom or pan while the card is up.
    override func scrollWheel(with event: NSEvent) {}
    override func magnify(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
}
