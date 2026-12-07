import AppKit
import UniformTypeIdentifiers

let version = "0.1.0"
let launchTime = ProcessInfo.processInfo.systemUptime

/// The .app this binary lives in, if any. The `uview` command is a symlink to the app's own
/// executable, so resolve that first.
let appBundle: URL? = {
    let exe = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        .resolvingSymlinksInPath()
    let app = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return app.pathExtension == "app" ? app : nil
}()

let usage = """
    uview \(version): a minimal, fast image viewer.

    USAGE
      uview <files or folders...>   open them; one file also browses its folder
      uview --set-default           make uview the default viewer for images
      uview --unset-default         give images back to Preview
      uview --config                open the config file in $EDITOR
      uview --version

    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("uview: \(message)\n".utf8))
    exit(1)
}

let imageTypes: [UTType] = [
    .image, .png, .jpeg, .gif, .webP, .heic, .heif, .tiff, .bmp, .svg, .ico, .rawImage,
] + ["public.avif", "public.jpeg-2000", "com.adobe.photoshop-image"].compactMap { UTType($0) }

func setDefaultViewer(_ app: URL) {
    let group = DispatchGroup()
    var failed: [String] = []
    let lock = NSLock()
    for type in imageTypes {
        group.enter()
        NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type) { error in
            if let error {
                lock.lock(); failed.append("\(type.identifier): \(error.localizedDescription)"); lock.unlock()
            }
            group.leave()
        }
    }
    if group.wait(timeout: .now() + 20) == .timedOut { fail("timed out waiting for macOS") }
    if failed.count == imageTypes.count { fail(failed[0]) }
    // public.image is abstract and macOS may refuse it; the concrete types are what count.
    for f in failed where !f.hasPrefix("public.image:") {
        FileHandle.standardError.write(Data("uview: \(f)\n".utf8))
    }
    print("Images now open with \(app.deletingPathExtension().lastPathComponent).")
}

func openConfig() -> Never {
    ConfigFile.ensureExists()
    let path = ConfigFile.url.path
    let env = ProcessInfo.processInfo.environment
    let editor = [env["VISUAL"], env["EDITOR"]].compactMap { $0 }.first { !$0.isEmpty }
    let argv: [String] = editor.map { ["/bin/sh", "-c", "exec \($0) \"$1\"", "sh", path] }
        ?? ["/usr/bin/open", "-t", path]
    var cargs = argv.map { strdup($0) } + [nil]
    execv(argv[0], &cargs)
    fail("can't start the editor")
}

/// Hands the files to the app (starting it if needed) and returns, so the shell isn't held.
func forward(_ urls: [URL], to app: URL) -> Never {
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = true
    let done = DispatchSemaphore(value: 0)
    var problem: Error?
    NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: cfg) { _, error in
        problem = error
        done.signal()
    }
    if done.wait(timeout: .now() + 15) == .timedOut { fail("timed out starting the app") }
    if let problem { fail(problem.localizedDescription) }
    exit(0)
}

func runApp(_ urls: [URL]) -> Never {
    let app = NSApplication.shared
    let delegate = AppDelegate(initial: urls)
    delegate.viewer.staysResident = appBundle != nil && urls.isEmpty
    app.delegate = delegate
    app.setActivationPolicy(urls.isEmpty ? .accessory : .regular)
    app.run()
    exit(0)
}

var args = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") }
// LaunchServices starts the app with no arguments and no terminal.
if args.isEmpty && isatty(STDIN_FILENO) == 0 { runApp([]) }

var foreground = false
if args.first == "--foreground" { foreground = true; args.removeFirst() }

switch args.first {
case nil, "--help", "-h", "help":
    print(usage, terminator: "")
    exit(0)
case "--version", "-v", "version":
    print("uview \(version)")
    exit(0)
case "--config":
    openConfig()
case "--set-default":
    guard let appBundle else { fail("--set-default needs the installed app (scripts/build-app.sh --install)") }
    setDefaultViewer(appBundle)
    exit(0)
case "--unset-default":
    setDefaultViewer(URL(fileURLWithPath: "/System/Applications/Preview.app"))
    exit(0)
case let flag? where flag.hasPrefix("--"):
    fail("unknown option \(flag)\n\n\(usage)")
default:
    break
}

let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let urls = args.map { URL(fileURLWithPath: $0, relativeTo: cwd).standardizedFileURL }
for (arg, url) in zip(args, urls) where !FileManager.default.fileExists(atPath: url.path) {
    fail("no such file: \(arg)")
}
// Outside a bundle (swift run) or with --foreground, be the viewer ourselves.
if let appBundle, !foreground { forward(urls, to: appBundle) }
runApp(urls)
