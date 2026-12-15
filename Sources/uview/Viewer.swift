import AppKit

final class ViewerWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The window's content view: hosts the canvas, the hover controls and the settings card,
/// and reports pointer movement so the controls know when to appear.
final class RootView: NSView {
    var onPointer: ((CGPoint?) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self))
    }

    override func mouseMoved(with event: NSEvent) { onPointer?(convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { onPointer?(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { onPointer?(nil) }
}

/// Owns the single viewer window, the file list and the current position in it.
final class Viewer: NSObject, NSWindowDelegate {
    private(set) var config: Config
    /// When false (development runs outside the .app) closing the window quits.
    var staysResident = true

    private let store = ImageStore()
    private var files: [URL] = []
    private var index = 0
    private var shownURL: URL?
    private var fullRequested: URL?
    private var generation = 0
    private var isFullscreen = false

    private var window: ViewerWindow?
    private let root = RootView()
    private let canvas = CanvasView()
    private var controls: Controls!
    private var settings: SettingsOverlay?
    private var browser: BrowserView?
    /// The image was opened from the browser, so closing it goes back there.
    private var fromBrowser = false
    private var matcher = KeyMatcher()
    /// Opens the system file panel; set by the app delegate.
    private var watcher: ConfigFile?
    private var firstFrame: (() -> Void)?
    private var openedAt: TimeInterval?
    private let timing = ProcessInfo.processInfo.environment["UVIEW_TIMING"] != nil

    override init() {
        ConfigFile.ensureExists()
        let (cfg, errors) = ConfigFile.load()
        config = cfg
        super.init()
        errors.forEach { FileHandle.standardError.write(Data("uview: config: \($0)\n".utf8)) }
        canvas.viewer = self
        canvas.pixelArt = cfg.pixelArt
        canvas.autoresizingMask = [.width, .height]
        root.wantsLayer = true
        root.addSubview(canvas)
        controls = Controls(root: root) { [weak self] in self?.perform($0) }
        controls.fade = TimeInterval(cfg.controlsFadeMs) / 1000
        root.onPointer = { [weak self] p in
            guard let self else { return }
            self.controls.pointer(at: self.settings == nil && self.browser == nil ? p : nil)
        }
        store.countLimit = 2 * cfg.prefetch + 5
        watcher = ConfigFile { [weak self] in self?.apply(ConfigFile.load().0) }
        // A change that happens while the app is hidden is picked up when it's shown again.
        for name in [NSApplication.didChangeScreenParametersNotification, NSApplication.didUnhideNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(refitToScreen), name: name, object: nil)
        }
    }

    /// The image being looked at, even before it has decoded.
    private var current: URL? { files.indices.contains(index) ? files[index] : nil }

    var hasWindow: Bool { window?.isVisible ?? false }

    // MARK: Opening

    func open(_ urls: [URL], fromBrowser: Bool = false) {
        guard !urls.isEmpty else { return }
        self.fromBrowser = fromBrowser
        hideBrowser()
        matcher.reset()
        Recents.add(FileList.isDirectory(urls[0]) ? urls[0] : urls[0].deletingLastPathComponent())
        openedAt = ProcessInfo.processInfo.systemUptime
        generation += 1
        let gen = generation
        canvas.resetView()
        if urls.count == 1, !FileList.isDirectory(urls[0]) {
            // Show the file first; list its folder in the background so a huge folder
            // never delays the first frame.
            let file = urls[0]
            files = [file]
            index = 0
            presentWindow()
            showCurrent()
            DispatchQueue.global(qos: .userInitiated).async {
                // The same order as the browser, so stepping matches the list.
                var list = SortOrder.current.apply(BrowserItem.list(file.deletingLastPathComponent()) ?? [])
                    .filter { !$0.isFolder }.map(\.url)
                var at = list.firstIndex { $0.lastPathComponent == file.lastPathComponent }
                if at == nil { list.insert(file, at: 0); at = 0 }
                DispatchQueue.main.async {
                    guard gen == self.generation, self.hasWindow else { return }
                    list[at!] = file
                    self.files = list
                    self.index = at!
                    self.prefetch(direction: 1)
                    self.updateInfo()
                }
            }
        } else {
            files = FileList.expand(urls)
            index = 0
            presentWindow()
            if files.isEmpty {
                shownURL = nil
                Recents.lastFolder = urls[0]   // so esc goes to this folder
                canvas.showMessage("No images here", color: messageColor)
                updateInfo()
            } else {
                showCurrent()
            }
        }
    }

    private var targetScreen: NSScreen? {
        if let s = window?.screen, hasWindow { return s }
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
    }

    private func targetFrame(on screen: NSScreen) -> CGRect {
        if isFullscreen { return screen.frame }
        let vf = screen.visibleFrame
        let m = min(config.margin, min(vf.width, vf.height) / 2 - 50)
        return vf.insetBy(dx: m, dy: m)
    }

    private func presentWindow() {
        guard let screen = targetScreen else { return }
        store.fitPixels = Int(max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor)
        if window == nil {
            let w = ViewerWindow(contentRect: targetFrame(on: screen), styleMask: [.borderless],
                                 backing: .buffered, defer: false)
            w.hasShadow = false
            w.isReleasedWhenClosed = false
            w.animationBehavior = .none
            w.collectionBehavior = [.fullScreenNone, .moveToActiveSpace]
            w.acceptsMouseMovedEvents = true
            w.delegate = self
            root.frame = CGRect(origin: .zero, size: w.frame.size)
            canvas.frame = root.bounds
            w.contentView = root
            window = w
            applyBackground()
        }
        guard let window else { return }
        if !window.isVisible {
            window.setFrame(targetFrame(on: screen), display: false)
            NSApp.setActivationPolicy(.regular)
        }
        window.makeKeyAndOrderFront(nil)
        if settings == nil { window.makeFirstResponder(browser ?? canvas) }
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Showing

    private func showCurrent(direction: Int = 1) {
        guard files.indices.contains(index) else { return }
        let url = files[index]
        var wanted: Set<URL> = [url]
        for d in 1...max(1, config.prefetch) where config.prefetch > 0 {
            for i in [index + d, index - d] where files.indices.contains(i) { wanted.insert(files[i]) }
        }
        store.pin(wanted)
        // At a zoom the screen-sized decode can't serve, ask for full resolution up front so
        // the image never appears soft first.
        let full = config.persistZoom && canvas.needsFull
        store.request(url, full: full, urgent: true) { [weak self] decoded in
            guard let self, self.files.indices.contains(self.index), self.files[self.index] == url
            else { return }
            self.display(decoded, url)
        }
        prefetch(direction: direction, full: full)
    }

    private func prefetch(direction: Int, full: Bool = false) {
        guard config.prefetch > 0 else { return }
        for d in 1...config.prefetch {
            for i in [index + d * direction, index - d * direction] where files.indices.contains(i) {
                store.request(files[i], full: full, urgent: false)
            }
        }
    }

    private func display(_ decoded: Decoded?, _ url: URL) {
        let hadImage = shownURL != nil
        shownURL = url
        fullRequested = nil
        if let decoded {
            canvas.show(decoded, keepView: config.persistZoom && hadImage)
        } else {
            canvas.showMessage("Can't open \(url.lastPathComponent)", color: messageColor)
        }
        window?.title = url.lastPathComponent
        updateInfo()
        if timing, let t = openedAt {
            openedAt = nil
            let ms = (ProcessInfo.processInfo.systemUptime - t) * 1000
            FileHandle.standardError.write(Data(String(format: "open to image: %.1f ms\n", ms).utf8))
        }
        if let f = firstFrame { firstFrame = nil; f() }
    }

    /// Called after every canvas layout: fetches full resolution once the zoom outgrows the
    /// screen-sized decode.
    func canvasDidLayout() {
        updateInfo()
        guard canvas.needsFull, let url = shownURL, fullRequested != url else { return }
        fullRequested = url
        store.request(url, full: true, urgent: true) { [weak self] decoded in
            guard let self, self.shownURL == url, let decoded else { return }
            self.canvas.show(decoded, keepView: true)
        }
    }

    private func updateInfo() {
        guard let url = shownURL, canvas.decoded != nil else {
            controls.setInfo(shownURL?.lastPathComponent ?? "")
            return
        }
        let percent = Int((canvas.pixelScale * 100).rounded())
        controls.setInfo("\(index + 1) / \(files.count)    \(url.lastPathComponent)    \(percent)%")
    }

    private var messageColor: NSColor {
        config.background.luminance > 0.5 ? NSColor.black.withAlphaComponent(0.6)
                                          : NSColor.white.withAlphaComponent(0.6)
    }

    // MARK: Actions

    func handleKey(_ event: NSEvent) -> Bool {
        // The browser has its own keys; only closing and quitting reach past it.
        guard let chord = KeyChord(event: event) else { return false }
        if browser != nil, let a = config.keys[chord], a != .close, a != .quit { return false }
        switch matcher.feed(chord, config.keys) {
        case .action(let action): perform(action); return true
        case .waiting: return true
        case .unbound: return false
        }
    }

    func perform(_ action: Action) {
        switch action {
        case .prev: go(to: index - 1)
        case .next: go(to: index + 1)
        case .first: go(to: 0)
        case .last: go(to: files.count - 1)
        case .fit: canvas.fit()
        case .actual: canvas.actual()
        case .zoomIn: canvas.zoom(by: 1.25)
        case .zoomOut: canvas.zoom(by: 0.8)
        case .fullscreen: toggleFullscreen()
        case .settings: toggleSettings()
        case .browse: showBrowser(at: current?.deletingLastPathComponent(), select: current)
        case .close: close()
        case .quit: NSApp.terminate(nil)
        }
    }

    private func go(to i: Int) {
        guard files.indices.contains(i), i != index else { return }
        let direction = i > index ? 1 : -1
        index = i
        showCurrent(direction: direction)
    }

    /// Covers the whole screen, menu bar included, without macOS's separate Space or its animation.
    private func toggleFullscreen() {
        guard let window, let screen = window.screen ?? targetScreen else { return }
        isFullscreen.toggle()
        NSApp.presentationOptions = isFullscreen ? [.autoHideMenuBar, .autoHideDock] : []
        // The options change the visible frame, but only a newly fetched NSScreen knows it.
        window.setFrame(targetFrame(on: window.screen ?? screen), display: true)
    }

    func toggleSettings() {
        if let s = settings {
            settings = nil
            s.closing = true
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.1
                s.animator().alphaValue = 0
            }, completionHandler: { s.removeFromSuperview() })
            window?.makeFirstResponder(browser ?? canvas)
        } else {
            let s = SettingsOverlay(viewer: self)
            s.frame = root.bounds
            s.alphaValue = 0
            root.addSubview(s)
            settings = s
            controls.pointer(at: nil)
            window?.makeFirstResponder(s)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                s.animator().alphaValue = 1
            }
        }
    }

    func close() {
        matcher.reset()
        if settings != nil { toggleSettings() }
        if browser == nil, fromBrowser, let url = current {
            showBrowser(at: url.deletingLastPathComponent(), select: url)
            return
        }
        fromBrowser = false
        hideBrowser()
        Trash.batches = []
        if isFullscreen { toggleFullscreen() }
        generation += 1
        window?.orderOut(nil)
        files = []
        shownURL = nil
        fullRequested = nil
        canvas.clear()
        store.clear()
        guard staysResident else { NSApp.terminate(nil); return }
        // Stay loaded, without a Dock icon, so the next open is instant.
        NSApp.hide(nil)
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: Browser

    /// Shows uview's own file browser in the window, at `dir` (or where it was last left).
    func showBrowser(at dir: URL? = nil, select: URL? = nil) {
        let folder = dir ?? Recents.startFolder
        matcher.reset()
        generation += 1
        files = []
        shownURL = nil
        fullRequested = nil
        canvas.clear()
        store.pin([])
        controls.setInfo("")
        controls.pointer(at: nil)
        if let b = browser {
            b.load(folder, select: select)
        } else {
            let b = BrowserView(viewer: self, dir: folder, select: select)
            b.frame = root.bounds
            root.addSubview(b, positioned: settings == nil ? .above : .below, relativeTo: settings)
            browser = b
        }
        presentWindow()
        if let f = firstFrame {
            firstFrame = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: f)
        }
    }

    private func hideBrowser() {
        guard let b = browser else { return }
        browser = nil
        b.removeFromSuperview()
        if settings == nil { window?.makeFirstResponder(canvas) }
    }


    // MARK: Config

    /// Settings changed in the app go to the file; the file watcher is what applies them, but
    /// applying here too keeps the card responsive.
    func writeSetting(_ key: String, _ literal: String) {
        ConfigFile.set(key, to: literal)
        apply(ConfigFile.load().0)
    }

    private func apply(_ new: Config) {
        guard new != config else { return }
        config = new
        applyBackground()
        if let window, let screen = window.screen, window.isVisible {
            window.setFrame(targetFrame(on: screen), display: true)
        }
        controls.fade = TimeInterval(new.controlsFadeMs) / 1000
        store.countLimit = 2 * new.prefetch + 5
        canvas.pixelArt = new.pixelArt
        if shownURL != nil { prefetch(direction: 1) }
        settings?.refresh()
        browser?.restyle()
    }

    private func applyBackground() {
        window?.isOpaque = config.background.a >= 1
        window?.backgroundColor = config.background.nsColor
    }

    func windowDidChangeScreen(_ notification: Notification) { refitToScreen() }

    /// The window is sized to its screen, so it has to follow when that screen changes: a
    /// monitor plugged in or removed, mirroring switched, or a new resolution or scaling.
    @objc private func refitToScreen() {
        guard let window, window.isVisible, let screen = window.screen ?? targetScreen else { return }
        store.fitPixels = Int(max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor)
        let frame = targetFrame(on: screen)
        if window.frame != frame { window.setFrame(frame, display: true) }
    }

    // MARK: Checking the look without a screen recording

    /// Runs `actions` (action names, or "controls" to reveal the hover controls), then writes
    /// the window to a PNG and quits. Driven by UVIEW_SNAPSHOT / UVIEW_ACTIONS.
    func snapshot(to path: String?, actions: [String]) {
        firstFrame = { [weak self] in self?.run(actions[...], then: path) }
    }

    private func run(_ actions: ArraySlice<String>, then path: String?) {
        guard let a = actions.first else {
            if let path { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.writeSnapshot(path) } }
            return
        }
        if a == "controls" { controls.showAll() }
        else if a.hasPrefix("/") { browser?.typeSearch(String(a.dropFirst())) }
        else if a == "down" { browser?.list.move(by: 1) }
        else if a == "open" { browser?.openSelected() }
        else if a == "up" { browser?.up() }
        else if a.hasPrefix("keys:") { browser?.press(String(a.dropFirst(5))) }
        else if let action = Action(rawValue: a) { perform(action) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { self.run(actions.dropFirst(), then: path) }
    }

    private func writeSnapshot(_ path: String) {
        let b = root.bounds
        let scale = window?.backingScaleFactor ?? 2
        guard let ctx = CGContext(
            data: nil, width: Int(b.width * scale), height: Int(b.height * scale),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let layer = root.layer
        else { exit(1) }
        ctx.setFillColor(config.background.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        ctx.scaleBy(x: scale, y: scale)
        // render(in:) ignores the layer's nearest-neighbour filter, so mirror it here.
        ctx.interpolationQuality = .none
        layer.render(in: ctx)
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        exit(0)
    }

    func onFirstFrame(_ body: @escaping () -> Void) { firstFrame = body }
}
