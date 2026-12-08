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

// LSSetDefaultRoleHandlerForContentType is deprecated, but unlike
// NSWorkspace.setDefaultApplication it doesn't ask the user to confirm every type.
func setDefaultViewer(_ app: URL) {
    guard let id = Bundle(url: app)?.bundleIdentifier else { fail("no bundle id in \(app.path)") }
    // The handler is set by bundle id, so make sure macOS knows this copy of the app.
    LSRegisterURL(app as CFURL, true)
    var changed = 0
    for type in imageTypes {
        let status = LSSetDefaultRoleHandlerForContentType(type.identifier as CFString, .all, id as CFString)
        if status == noErr { if type != .image { changed += 1 } }
        // public.image is abstract and macOS may refuse it; the concrete types are what count.
        else if type != .image { FileHandle.standardError.write(Data("uview: \(type.identifier): error \(status)\n".utf8)) }
    }
    if changed == 0 { fail("macOS refused every image type") }
    let now = NSWorkspace.shared.urlForApplication(toOpen: .png)
    if now?.resolvingSymlinksInPath().path != app.resolvingSymlinksInPath().path {
        fail("PNGs still open with \(now?.path ?? "nothing"); another copy of the app may be registered")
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
var foreground = false
if args.first == "--foreground" { foreground = true; args.removeFirst() }
// LaunchServices (Dock, Finder, Spotlight) starts the app with no arguments, as a child of
// launchd; a script or a shell running plain `uview` gets the usage instead.
if args.isEmpty && (getppid() == 1 || foreground) { runApp([]) }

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
