import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    let viewer = Viewer()
    private let initial: [URL]
    private var opened = false

    init(initial: [URL]) {
        self.initial = initial
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMenu()
        viewer.onChooseFiles = { [weak self] dir in self?.openPanel(from: dir) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = ProcessInfo.processInfo.environment
        if env["UVIEW_SNAPSHOT"] != nil || env["UVIEW_ACTIONS"] != nil {
            viewer.snapshot(to: env["UVIEW_SNAPSHOT"], actions: env["UVIEW_ACTIONS"]?.split(separator: ",").map(String.init) ?? [])
        } else if env["UVIEW_TIMING"] != nil {
            viewer.onFirstFrame {
                let ms = (ProcessInfo.processInfo.systemUptime - launchTime) * 1000
                FileHandle.standardError.write(Data(String(format: "first frame: %.0f ms\n", ms).utf8))
            }
        }
        if !initial.isEmpty {
            opened = true
            viewer.open(initial)
        } else {
            // Launched bare (Finder double-click): files from an open event arrive just after
            // launch, so only ask for one when nothing came.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in
                if !opened { viewer.showBrowser() }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        opened = true
        viewer.open(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !viewer.hasWindow { viewer.showBrowser() }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @objc func chooseFiles() { openPanel(from: nil) }

    /// The system file panel, for anyone who'd rather use it than uview's own browser.
    func openPanel(from dir: URL?) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.directoryURL = dir
        panel.allowedContentTypes = [.image, .folder]
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            viewer.open(panel.urls)
        } else if !viewer.hasWindow {
            // Nothing chosen: go back to waiting in the background, or quit a bare launch.
            guard opened else { NSApp.terminate(nil); return }
            NSApp.hide(nil)
            NSApp.setActivationPolicy(.accessory)
        }
    }

    @objc func showSettings() {
        if viewer.hasWindow { viewer.perform(.settings) } else { NSWorkspace.shared.open(ConfigFile.url) }
    }

    @objc func closeWindow() { viewer.close() }

    private func makeMenu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide uview", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit uview", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = NSMenu(title: "File")
        file.addItem(withTitle: "Open…", action: #selector(chooseFiles), keyEquivalent: "o")
        file.addItem(withTitle: "Close", action: #selector(closeWindow), keyEquivalent: "w")
        for menu in [app, file] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }
}
