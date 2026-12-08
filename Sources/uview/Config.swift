import AppKit

enum PixelArt: String, CaseIterable { case auto, on, off }

struct RGBA: Equatable {
    var r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat

    init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    /// Accepts #rgb, #rrggbb and #rrggbbaa (the leading # is optional).
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let rgba = s.count == 6 ? (v << 8) | 0xff : v
        r = CGFloat((rgba >> 24) & 0xff) / 255
        g = CGFloat((rgba >> 16) & 0xff) / 255
        b = CGFloat((rgba >> 8) & 0xff) / 255
        a = CGFloat(rgba & 0xff) / 255
    }

    var hex: String {
        let c = [r, g, b, a].map { Int(($0 * 255).rounded()) }
        let rgb = String(format: "#%02x%02x%02x", c[0], c[1], c[2])
        return c[3] == 255 ? rgb : rgb + String(format: "%02x", c[3])
    }

    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
    /// Perceived brightness, used to pick readable overlay colours.
    var luminance: CGFloat { 0.2126 * r + 0.7152 * g + 0.0722 * b }
}

enum Action: String, CaseIterable {
    case prev, next, first, last, fit, actual
    case zoomIn = "zoom_in", zoomOut = "zoom_out"
    case fullscreen, settings, browse, close, quit
}

struct KeyChord: Hashable {
    var key: String
    var cmd = false, ctrl = false, opt = false, shift = false

    private static let aliases = [
        "escape": "esc", "return": "enter", "←": "left", "→": "right", "↑": "up", "↓": "down",
        "comma": ",", "period": ".", "plus": "+", "minus": "-",
    ]
    private static let named: [UInt16: String] = [
        53: "esc", 36: "enter", 76: "enter", 48: "tab", 49: "space", 51: "backspace",
        117: "delete", 123: "left", 124: "right", 125: "down", 126: "up",
        115: "home", 119: "end", 116: "pageup", 121: "pagedown",
    ]

    /// "left", "q", "G", "cmd+w", "shift+space", or a sequence of plain keys like "gg".
    /// Printable keys keep their case, so "g" and "G" are different keys.
    init?(_ spec: String) {
        var s = spec.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        var key = ""
        if s.hasSuffix("+") { key = "+"; s.removeLast(); if s.hasSuffix("+") { s.removeLast() } }
        var parts = s.split(separator: "+").map(String.init)
        if key.isEmpty { guard let last = parts.popLast() else { return nil }; key = last }
        for p in parts {
            switch p.lowercased() {
            case "cmd", "command", "super": cmd = true
            case "ctrl", "control": ctrl = true
            case "opt", "option", "alt": opt = true
            case "shift": shift = true
            default: return nil
            }
        }
        let lower = key.lowercased()
        if let alias = Self.aliases[lower] { key = alias } else if Self.named.values.contains(lower) { key = lower }
        // With Cmd or Ctrl the event's letter is lower case ("cmd+W" is cmd+w), and
        // "shift+g" is the character "G".
        if !Self.named.values.contains(key) {
            if cmd || ctrl { key = key.lowercased() } else if shift && key.count == 1 { key = key.uppercased() }
        }
        self.key = key
        // Shift is part of the character itself for printable keys ("+", "?", "G").
        if !Self.named.values.contains(self.key) { shift = false }
        if isSequence && (cmd || ctrl || opt) { return nil }
    }

    /// The typed character with Shift's case and nothing else: Caps Lock is ignored, and
    /// with Cmd or Ctrl held letters are lower case. nil for arrows, F-keys and the like.
    static func characters(_ event: NSEvent) -> String? {
        guard event.specialKey == nil, var c = event.charactersIgnoringModifiers, !c.isEmpty else { return nil }
        let m = event.modifierFlags
        if m.contains(.command) || m.contains(.control) { c = c.lowercased() }
        else if m.contains(.capsLock) { c = m.contains(.shift) ? c.uppercased() : c.lowercased() }
        return c
    }

    init(key: String, cmd: Bool = false, ctrl: Bool = false, opt: Bool = false, shift: Bool = false) {
        self.key = key; self.cmd = cmd; self.ctrl = ctrl; self.opt = opt; self.shift = shift
    }

    /// Two or more plain characters typed one after another, like "gg".
    var isSequence: Bool { key.count > 1 && !isNamed }
    var isNamed: Bool { Self.named.values.contains(key) }

    init?(event: NSEvent) {
        let m = event.modifierFlags
        if let name = Self.named[event.keyCode] {
            key = name
            shift = m.contains(.shift)
        } else {
            guard let c = Self.characters(event) else { return nil }
            key = c
        }
        cmd = m.contains(.command); ctrl = m.contains(.control); opt = m.contains(.option)
    }
}

/// Turns key presses into actions, holding plain characters that start a sequence like "gg".
struct KeyMatcher {
    private(set) var pending = ""

    enum Result: Equatable { case action(Action), waiting, unbound }

    mutating func reset() { pending = "" }

    mutating func feed(_ chord: KeyChord, _ keys: [KeyChord: Action]) -> Result {
        let hadPending = !pending.isEmpty
        let result = step(chord, keys)
        // A key that breaks a sequence may start a new one, or be bound on its own.
        if hadPending, pending.isEmpty, case .unbound = result { return step(chord, keys) }
        return result
    }

    private mutating func step(_ chord: KeyChord, _ keys: [KeyChord: Action]) -> Result {
        if !chord.cmd, !chord.ctrl, !chord.opt, chord.key.count == 1, !chord.isNamed {
            let typed = pending + chord.key
            if typed.count > 1, let action = keys[KeyChord(key: typed)] {
                pending = ""
                return .action(action)
            }
            if keys.keys.contains(where: { $0.isSequence && $0.key.count > typed.count && $0.key.hasPrefix(typed) }) {
                pending = typed
                return .waiting
            }
        }
        pending = ""
        return keys[chord].map { .action($0) } ?? .unbound
    }
}

struct Config: Equatable {
    var background = RGBA(hex: "#1e1e1e")!
    var margin: CGFloat = 0
    var persistZoom = true
    var pixelArt = PixelArt.auto
    var controlsFadeMs = 150
    var prefetch = 1
    var keys: [KeyChord: Action] = Config.defaultKeys

    static let defaultKeySpecs: [(Action, [String])] = [
        (.prev, ["left", "up", "h", "k"]), (.next, ["right", "down", "l", "j"]), (.first, ["gg"]), (.last, ["G"]),
        (.fit, ["0"]), (.actual, ["1"]), (.zoomIn, ["=", "+"]), (.zoomOut, ["-"]),
        (.fullscreen, ["f", "space", "enter"]), (.settings, [","]), (.browse, ["o", "esc"]), (.close, ["cmd+w"]),
        (.quit, ["cmd+q"]),
    ]
    static let defaultKeys: [KeyChord: Action] = {
        var m: [KeyChord: Action] = [:]
        for (action, specs) in defaultKeySpecs { for s in specs { m[KeyChord(s)!] = action } }
        return m
    }()

    static let template = """
        # uview config. Saved changes apply to the open window straight away.

        background = "#1e1e1e"   # colour behind the image; #rrggbbaa makes it see-through
        margin = 0               # px between the window and the screen edge
        persist_zoom = true      # keep zoom and pan when switching image
        pixel_art = "auto"       # nearest-neighbour scaling: "auto", "on" or "off"
        controls_fade_ms = 150   # fade time of the hover controls
        prefetch = 1             # images decoded ahead on each side

        # One key or a list per action. Modifiers: cmd, ctrl, opt, shift (e.g. "cmd+w").
        # Letters keep their case ("G" is shift+g), and "gg" means g pressed twice.
        [keys]
        prev = ["left", "up", "h", "k"]
        next = ["right", "down", "l", "j"]
        first = "gg"
        last = "G"
        fit = "0"
        actual = "1"
        zoom_in = ["=", "+"]
        zoom_out = "-"
        fullscreen = ["f", "space", "enter"]
        settings = ","
        browse = ["o", "esc"]     # back to the folder browser
        close = "cmd+w"
        quit = "cmd+q"

        """

    /// Parses the TOML subset the config uses. Unknown or bad entries are reported and skipped,
    /// so one typo never throws away the rest of the file.
    static func parse(_ text: String) -> (Config, [String]) {
        var cfg = Config()
        var errors: [String] = []
        var section = ""
        var seenActions = Set<Action>()
        for (n, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = TOML.splitComment(raw).content.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            func bad(_ why: String) { errors.append("line \(n + 1): \(why)") }
            if line.hasPrefix("[") {
                section = line.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { bad("expected key = value"); continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            guard let value = TOML.value(String(line[line.index(after: eq)...])) else {
                bad("can't read the value of \(key)"); continue
            }
            if section == "keys" {
                guard let action = Action(rawValue: key) else { bad("unknown action \(key)"); continue }
                if case .array = value {} else if value.strings.isEmpty {
                    bad("keys are strings, like \(key) = \"x\""); continue
                }
                let chords = value.strings.compactMap { KeyChord($0) }
                if chords.count != value.strings.count { bad("unknown key in \(key)") }
                // An action listed in the file replaces its default keys.
                if seenActions.insert(action).inserted {
                    cfg.keys = cfg.keys.filter { $0.value != action }
                }
                for c in chords { cfg.keys[c] = action }
                continue
            }
            guard section.isEmpty else { continue }
            switch (key, value) {
            case ("background", .string(let s)):
                if let c = RGBA(hex: s) { cfg.background = c } else { bad("bad colour \(s)") }
            case ("margin", .number(let v)): cfg.margin = max(0, v)
            case ("persist_zoom", .bool(let b)): cfg.persistZoom = b
            case ("pixel_art", .string(let s)):
                if let p = PixelArt(rawValue: s) { cfg.pixelArt = p } else { bad("pixel_art is auto, on or off") }
            case ("pixel_art", .bool(let b)): cfg.pixelArt = b ? .on : .off
            case ("controls_fade_ms", .number(let v)): cfg.controlsFadeMs = max(0, Int(v))
            case ("prefetch", .number(let v)): cfg.prefetch = min(8, max(0, Int(v)))
            case ("background", _), ("margin", _), ("persist_zoom", _), ("pixel_art", _),
                 ("controls_fade_ms", _), ("prefetch", _):
                bad("wrong type for \(key)")
            default: bad("unknown setting \(key)")
            }
        }
        return (cfg, errors)
    }
}

enum TOML {
    enum Value {
        case string(String), number(Double), bool(Bool), array([Value])
        var strings: [String] {
            switch self {
            case .string(let s): return [s]
            case .array(let a): return a.flatMap(\.strings)
            default: return []
            }
        }
    }

    /// Splits a line into its content and trailing `# comment`, ignoring # inside strings.
    static func splitComment(_ line: String) -> (content: String, comment: String) {
        var quote: Character?
        for i in line.indices {
            let c = line[i]
            if let q = quote { if c == q { quote = nil } }
            else if c == "\"" || c == "'" { quote = c }
            else if c == "#" { return (String(line[..<i]), String(line[i...])) }
        }
        return (line, "")
    }

    static func value(_ raw: String) -> Value? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s == "true" { return .bool(true) }
        if s == "false" { return .bool(false) }
        if s.count >= 2, let q = s.first, q == "\"" || q == "'", s.last == q {
            return .string(String(s.dropFirst().dropLast()))
        }
        if s.hasPrefix("["), s.hasSuffix("]") {
            var items: [Value] = []
            var current = ""
            var quote: Character?
            for c in s.dropFirst().dropLast() {
                if let q = quote { current.append(c); if c == q { quote = nil } }
                else if c == "\"" || c == "'" { quote = c; current.append(c) }
                else if c == "," {
                    guard let v = value(current) else { return nil }
                    items.append(v); current = ""
                } else { current.append(c) }
            }
            if !current.trimmingCharacters(in: .whitespaces).isEmpty {
                guard let v = value(current) else { return nil }
                items.append(v)
            }
            return .array(items)
        }
        if let d = Double(s.replacingOccurrences(of: "_", with: "")), d.isFinite, abs(d) < 1e9 { return .number(d) }
        return nil
    }
}

/// The config file on disk: creates it, edits single values in place, and watches it for changes.
final class ConfigFile {
    static let url: URL = {
        let env = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        let base = env.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        return base.appendingPathComponent("uview/config.toml")
    }()

    static func ensureExists() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: url.path) else { return }
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Config.template.write(to: url, atomically: true, encoding: .utf8)
    }

    static func load() -> (Config, [String]) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return (Config(), []) }
        return Config.parse(text)
    }

    /// Rewrites one top-level `key = value` line, keeping comments and everything else as is.
    static func set(_ key: String, to literal: String) {
        ensureExists()
        let target = url.resolvingSymlinksInPath()
        guard let text = try? String(contentsOf: target, encoding: .utf8) else { return }
        try? setting(key, to: literal, in: text).write(to: target, atomically: true, encoding: .utf8)
    }

    /// `text` with one top-level setting changed, or added before the first section.
    static func setting(_ key: String, to literal: String, in text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        var firstSection = lines.count
        var done = false
        for (i, raw) in lines.enumerated() {
            let (content, comment) = TOML.splitComment(raw)
            let trimmed = content.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { firstSection = i; break }
            guard let eq = trimmed.firstIndex(of: "="),
                  trimmed[..<eq].trimmingCharacters(in: .whitespaces) == key else { continue }
            var line = "\(key) = \(literal)"
            if !comment.isEmpty {
                // Keep the comment in its old column when the new value still fits before it.
                line += String(repeating: " ", count: max(1, content.count - line.count)) + comment
            }
            lines[i] = line
            done = true
            break
        }
        if !done {
            var at = firstSection
            while at > 0, lines[at - 1].trimmingCharacters(in: .whitespaces).isEmpty
                    || (at == firstSection && lines[at - 1].hasPrefix("#")) { at -= 1 }
            lines.insert("\(key) = \(literal)", at: at)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Watching

    private var sources: [DispatchSourceFileSystemObject] = []
    private var pending: DispatchWorkItem?
    private let onChange: () -> Void

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        rearm()
    }

    /// Editors save in different ways (in place, or write-then-rename), so watch both the file
    /// and its folder, and re-arm after every event because a rename leaves the old fd stale.
    private func rearm() {
        sources.forEach { $0.cancel() }
        sources = []
        let file = Self.url.resolvingSymlinksInPath()
        var paths = [file.path, file.deletingLastPathComponent().path]
        if file != Self.url { paths.append(Self.url.deletingLastPathComponent().path) }
        for path in paths {
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .attrib], queue: .main)
            src.setEventHandler { [weak self] in self?.changed() }
            src.setCancelHandler { Darwin.close(fd) }
            src.resume()
            sources.append(src)
        }
    }

    private func changed() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.rearm()
            self?.onChange()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: work)
    }
}
