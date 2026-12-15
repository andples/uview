import AppKit
import ImageIO

/// Recently viewed folders, newest first, and the folder the browser last showed.
/// UVIEW_DEFAULTS names another defaults suite, so test runs leave the real list alone.
enum Recents {
    static let defaults: UserDefaults = {
        if let s = ProcessInfo.processInfo.environment["UVIEW_DEFAULTS"], !s.isEmpty,
           let d = UserDefaults(suiteName: s) { return d }
        return .standard
    }()
    private static let key = "recentFolders"
    private static let lastKey = "lastFolder"
    static let limit = 9

    static var folders: [URL] {
        (defaults.stringArray(forKey: key) ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static func add(_ dir: URL) {
        var list = defaults.stringArray(forKey: key) ?? []
        list.removeAll { $0 == dir.path }
        list.insert(dir.path, at: 0)
        defaults.set(Array(list.prefix(limit)), forKey: key)
    }

    static var lastFolder: URL? {
        get { defaults.string(forKey: lastKey).map { URL(fileURLWithPath: $0, isDirectory: true) } }
        set { defaults.set(newValue?.path, forKey: lastKey) }
    }

    /// Where the browser opens: the last folder browsed, else the latest recent, else ~/Pictures.
    static var startFolder: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates: [URL?] = [lastFolder, folders.first, home.appendingPathComponent("Pictures")]
        for candidate in candidates {
            if let c = candidate, FileList.isDirectory(c) { return c }
        }
        return home
    }
}

struct BrowserItem: Equatable {
    let url: URL
    let isFolder: Bool
    var size = 0
    var modified: Date?
    var created: Date?

    var name: String { url.lastPathComponent }

    /// Subfolders first, then images, each in Finder's name order. nil if the folder can't be read.
    static func list(_ dir: URL) -> [BrowserItem]? {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey,
                                      .creationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return nil }
        var folders: [BrowserItem] = [], images: [BrowserItem] = []
        for u in urls {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true {
                if v?.isPackage != true {
                    folders.append(BrowserItem(url: u, isFolder: true, modified: v?.contentModificationDate,
                                               created: v?.creationDate))
                }
            } else if FileList.isImage(u) {
                images.append(BrowserItem(url: u, isFolder: false, size: v?.fileSize ?? 0,
                                          modified: v?.contentModificationDate, created: v?.creationDate))
            }
        }
        let byName: (BrowserItem, BrowserItem) -> Bool = {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return folders.sorted(by: byName) + images.sorted(by: byName)
    }
}

/// How the browser (and stepping through images) orders a folder. Folders always come first.
struct SortOrder: Equatable {
    enum Key: String, CaseIterable {
        case name, modified, created, size, type

        /// The key after `s` that picks it.
        var letter: Character {
            switch self {
            case .name: return "n"
            case .modified: return "m"
            case .created: return "c"
            case .size: return "s"
            case .type: return "t"
            }
        }

        /// The natural first direction: A to Z, newest first, largest first.
        var startsDescending: Bool { self == .modified || self == .created || self == .size }
    }

    var key: Key = .name
    var descending = false

    static let `default` = SortOrder()

    /// Saved between runs, with the recent folders.
    static var current: SortOrder {
        get {
            let d = Recents.defaults
            guard let k = d.string(forKey: "sortKey").flatMap(Key.init(rawValue:)) else { return .default }
            return SortOrder(key: k, descending: d.bool(forKey: "sortDescending"))
        }
        set {
            Recents.defaults.set(newValue.key.rawValue, forKey: "sortKey")
            Recents.defaults.set(newValue.descending, forKey: "sortDescending")
        }
    }

    /// Picking the key already in use reverses it; a new key starts in its natural direction.
    func picking(_ k: Key) -> SortOrder {
        k == key ? SortOrder(key: k, descending: !descending) : SortOrder(key: k, descending: k.startsDescending)
    }

    var label: String {
        let arrow = descending ? "↓" : "↑"
        switch key {
        case .name: return "name \(descending ? "z-a" : "a-z")"
        case .modified: return "modified \(descending ? "newest" : "oldest") \(arrow)"
        case .created: return "created \(descending ? "newest" : "oldest") \(arrow)"
        case .size: return "size \(descending ? "largest" : "smallest") \(arrow)"
        case .type: return "type \(descending ? "z-a" : "a-z")"
        }
    }

    /// Folders first, then images; ties fall back to name order.
    func apply(_ items: [BrowserItem]) -> [BrowserItem] {
        func byName(_ a: BrowserItem, _ b: BrowserItem) -> ComparisonResult {
            a.name.localizedStandardCompare(b.name)
        }
        func compare(_ a: BrowserItem, _ b: BrowserItem) -> ComparisonResult {
            switch key {
            case .name: return byName(a, b)
            case .modified: return cmp(a.modified ?? .distantPast, b.modified ?? .distantPast)
            case .created: return cmp(a.created ?? .distantPast, b.created ?? .distantPast)
            case .size: return cmp(a.size, b.size)
            case .type:
                return a.url.pathExtension.lowercased().localizedStandardCompare(b.url.pathExtension.lowercased())
            }
        }
        func cmp<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
            a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
        }
        return items.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            var r = compare(a, b)
            if descending { r = r == .orderedAscending ? .orderedDescending : r == .orderedDescending ? .orderedAscending : r }
            if r == .orderedSame { r = byName(a, b) }
            return r == .orderedAscending
        }
    }
}

/// fzf-style matching: the query's characters in order, not necessarily together.
/// Smart case: a query with a capital letter matches case exactly. Accents are ignored.
enum Fuzzy {
    struct Match: Equatable { let score: Int; let positions: [Int] }

    static func match(_ query: String, _ name: String) -> Match? {
        if query.isEmpty { return Match(score: 0, positions: []) }
        let exact = query.contains { $0.isUppercase }
        let options: String.CompareOptions = exact ? [.diacriticInsensitive] : [.diacriticInsensitive, .caseInsensitive]
        // Fold one Character at a time, so positions still index the original name.
        func fold(_ c: Character) -> Character { String(c).folding(options: options, locale: nil).first ?? c }
        let q = query.map(fold)
        let original = Array(name)
        let n = original.map(fold)

        func isWordStart(_ i: Int) -> Bool {
            if i == 0 { return true }
            let prev = original[i - 1], c = original[i]
            return (!prev.isLetter && !prev.isNumber) || (prev.isLowercase && c.isUppercase)
                || (prev.isLetter && c.isNumber)
        }

        // Prefer the query as one piece: the first run that starts a word, else the first run.
        if q.count <= n.count {
            var best: Int?
            for i in 0...(n.count - q.count) where Array(n[i..<(i + q.count)]) == q {
                if best == nil { best = i }
                if isWordStart(i) { best = i; break }
            }
            if let i = best {
                let score = 1000 + (i == 0 ? 200 : 0) + (isWordStart(i) ? 100 : 0) - i - (n.count - q.count) / 4
                return Match(score: score, positions: Array(i..<(i + q.count)))
            }
        }

        // Otherwise in order, taking a later word start over an earlier mid-word character.
        func fits(_ rest: ArraySlice<Character>, after i: Int) -> Bool {
            var at = i + 1
            for ch in rest {
                guard let f = (at..<n.count).first(where: { n[$0] == ch }) else { return false }
                at = f + 1
            }
            return true
        }
        var positions: [Int] = []
        var from = 0
        for (k, ch) in q.enumerated() {
            guard let first = (from..<n.count).first(where: { n[$0] == ch }) else { return nil }
            var pick = first
            if !(k > 0 && positions.last == first - 1) && !isWordStart(first) {
                if let ws = (first..<n.count).first(where: { n[$0] == ch && isWordStart($0) }),
                   fits(q[(k + 1)...], after: ws) { pick = ws }
            }
            positions.append(pick)
            from = pick + 1
        }
        var score = 0
        for (k, p) in positions.enumerated() {
            if isWordStart(p) { score += 8 }
            if k > 0 && positions[k - 1] == p - 1 { score += 5 } else if k > 0 { score -= min(5, p - positions[k - 1] - 1) }
        }
        if positions.first == 0 { score += 10 }
        return Match(score: score, positions: positions)
    }
}

enum Format {
    static func size(_ bytes: Int) -> String {
        let units = ["B", "K", "M", "G", "T"]
        var v = Double(bytes), u = 0
        while v >= 1024 && u < units.count - 1 { v /= 1024; u += 1 }
        if u == 0 { return "\(bytes)B" }
        return v < 10 ? String(format: "%.1f%@", v, units[u]) : String(format: "%.0f%@", v, units[u])
    }

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let minute: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    static func date(_ d: Date?, time: Bool = false) -> String {
        guard let d else { return "" }
        return (time ? minute : day).string(from: d)
    }

    static func dims(_ s: CGSize?) -> String {
        guard let s, s.width > 0 else { return "" }
        return "\(Int(s.width))×\(Int(s.height))"
    }
}

/// Shared look: one monospaced font, and the foreground at a few strengths.
struct BrowserStyle {
    var fg: NSColor = .white
    let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    let bold = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
    let small = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    let row: CGFloat = 20
    var charWidth: CGFloat { ("0" as NSString).size(withAttributes: [.font: font]).width }

    func attrs(_ alpha: CGFloat, bold isBold: Bool = false, small isSmall: Bool = false) -> [NSAttributedString.Key: Any] {
        [.font: isSmall ? small : (isBold ? bold : font), .foregroundColor: fg.withAlphaComponent(alpha)]
    }
}

/// uview's own file browser, laid out like a terminal file manager: a dense list on the left,
/// a large preview on the right, a status line at the bottom, and vim keys with `/` search.
final class BrowserView: NSView {
    weak var viewer: Viewer?
    private(set) var dir: URL
    private(set) var items: [BrowserItem] = []
    var style = BrowserStyle()

    private let scroll = NSScrollView()
    let list = ListView()
    let preview = PreviewView()
    private var pendingG = false
    private var pendingD = false
    private var pendingMark = false
    private var pendingSort = false
    private(set) var sort = SortOrder.current
    /// A vim count typed before a motion or delete ("10" in 10k); nil when none.
    private(set) var count: Int?
    /// Where visual mode started (a row in the list); nil outside visual mode.
    private(set) var visualAnchor: Int?
    /// A one-off note in the status line, cleared by the next key.
    private var message: String?
    private var loadGeneration = 0
    private var listed = true
    /// The rows still belong to the previous folder while the new one is being read.
    private var loading = false

    // Search
    private(set) var query = ""
    private(set) var searching = false
    private var beforeSearch: URL?

    private let pad: CGFloat = 18
    private var listWidth: CGFloat { min(620, max(340, bounds.width * 0.4)) }
    private var headerHeight: CGFloat { shownRecents.isEmpty ? 26 : 44 }

    init(viewer: Viewer?, dir: URL, select: URL? = nil) {
        self.viewer = viewer
        self.dir = dir
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        list.browser = self
        preview.browser = self
        for v in [scroll, preview] as [NSView] { addSubview(v) }
        restyle()
        load(dir, select: select)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { NotificationCenter.default.removeObserver(self) }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    func restyle() {
        style.fg = (viewer?.config.background.luminance ?? 0) > 0.5 ? .black : .white
        list.style = style
        preview.style = style
        needsDisplay = true
        list.needsDisplay = true
        preview.needsDisplay = true
    }

    override func layout() {
        super.layout()
        let top = pad + headerHeight
        let bottom = bounds.height - pad - style.row
        scroll.frame = CGRect(x: pad - 6, y: top, width: listWidth, height: max(0, bottom - top - 6))
        preview.frame = CGRect(x: scroll.frame.maxX + 24, y: top,
                               width: max(0, bounds.width - scroll.frame.maxX - 24 - pad), height: max(0, bottom - top - 6))
        list.relayout(width: scroll.contentSize.width)
    }

    // MARK: Header and status line

    private var crumbs: [(rect: CGRect, url: URL)] = []
    /// The deepest folder on the current path, kept while you go up from it.
    private lazy var trail: URL = dir

    /// `dir` split into folders from the top, starting at ~ when it's inside home.
    static func crumbs(for dir: URL) -> [(label: String, url: URL)] {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        var out: [(String, URL)] = []
        var url = dir.standardizedFileURL
        while true {
            if url.path == home { out.append(("~", url)); break }
            if url.path == "/" { out.append(("/", url)); break }
            out.append((url.lastPathComponent, url))
            url = url.deletingLastPathComponent().standardizedFileURL
        }
        return out.reversed()
    }

    /// The folder just inside `parent` on the way to `deep`, so going up keeps your place.
    static func child(of parent: URL, toward deep: URL) -> URL? {
        var url = deep.standardizedFileURL
        let top = parent.standardizedFileURL.path
        while url.path != "/" {
            let up = url.deletingLastPathComponent().standardizedFileURL
            if up.path == top { return url }
            url = up
        }
        return nil
    }

    /// Whether `inner` is a folder somewhere inside `outer` (or is it).
    static func isInside(_ inner: URL, _ outer: URL) -> Bool {
        let a = inner.standardizedFileURL.path, b = outer.standardizedFileURL.path
        return a == b || a.hasPrefix(b == "/" ? "/" : b + "/")
    }

    override func resetCursorRects() {
        for c in crumbs { addCursorRect(c.rect, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let c = crumbs.first(where: { $0.rect.contains(p) }) { load(c.url, select: Self.child(of: c.url, toward: trail)); return }
        super.mouseDown(with: event)
    }

    /// The mouse's back button goes up a folder.
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 3 { up() } else { super.otherMouseDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        // The path as clickable crumbs: each parent folder takes you there.
        crumbs = []
        var x = pad
        // Folders below this one that you came up from stay on the end, dimmer, to go forward again.
        let parts = Self.crumbs(for: trail)
        let here = parts.lastIndex { $0.url.standardizedFileURL.path == dir.standardizedFileURL.path } ?? parts.count - 1
        for (n, part) in parts.enumerated() {
            let alpha: CGFloat = n == here ? 0.9 : (n < here ? 0.5 : 0.28)
            let text = NSAttributedString(string: part.label, attributes: style.attrs(alpha, bold: true))
            text.draw(at: CGPoint(x: x, y: pad - 2))
            let w = text.size().width
            if n != here { crumbs.append((CGRect(x: x, y: pad - 4, width: w, height: 18), part.url)) }
            x += w
            if n < parts.count - 1, part.label != "/" {
                let sep = NSAttributedString(string: " / ", attributes: style.attrs(0.25, bold: true))
                sep.draw(at: CGPoint(x: x, y: pad - 2))
                x += sep.size().width
            }
        }
        window?.invalidateCursorRects(for: self)
        let recents = shownRecents
        if !recents.isEmpty {
            let line = NSMutableAttributedString()
            for (n, url) in recents.enumerated() {
                line.append(NSAttributedString(string: "'\(n + 1)", attributes: style.attrs(0.7, small: true)))
                line.append(NSAttributedString(string: " \(url.lastPathComponent)   ", attributes: style.attrs(0.4, small: true)))
            }
            line.draw(at: CGPoint(x: pad, y: pad + 19))
        }

        let y = bounds.height - pad - style.row + 3
        let left = NSMutableAttributedString()
        if let a = visualAnchor {
            let n = abs(list.selected - a) + 1
            left.append(NSAttributedString(string: "-- VISUAL --", attributes: style.attrs(0.9, bold: true)))
            left.append(NSAttributedString(string: "   \(n) selected", attributes: style.attrs(0.5)))
        } else if pendingSort {
            let menu = SortOrder.Key.allCases.map { "\($0.letter) \($0.rawValue)" }.joined(separator: "  ")
            left.append(NSAttributedString(string: "sort:  ", attributes: style.attrs(0.9, bold: true)))
            left.append(NSAttributedString(string: menu + "   (again to reverse)", attributes: style.attrs(0.6)))
        } else if let message {
            left.append(NSAttributedString(string: message, attributes: style.attrs(0.75)))
        } else if searching || !query.isEmpty {
            left.append(NSAttributedString(string: "/", attributes: style.attrs(0.5)))
            left.append(NSAttributedString(string: query, attributes: style.attrs(0.95)))
            if searching { left.append(NSAttributedString(string: "▏", attributes: style.attrs(0.8))) }
            let n = list.rows.count
            left.append(NSAttributedString(string: "   \(n) match\(n == 1 ? "" : "es")", attributes: style.attrs(0.4)))
        } else if !listed {
            left.append(NSAttributedString(string: "can't read this folder", attributes: style.attrs(0.5)))
        } else {
            let folders = items.filter(\.isFolder).count, images = items.count - folders
            left.append(NSAttributedString(
                string: "\(folders) folder\(folders == 1 ? "" : "s")  \(images) image\(images == 1 ? "" : "s")",
                attributes: style.attrs(0.4)))
            left.append(NSAttributedString(string: "   sort: " + sort.label, attributes: style.attrs(0.3)))
        }
        left.draw(at: CGPoint(x: pad, y: y))
        let pos = list.rows.isEmpty ? "0/0" : "\(list.selected + 1)/\(list.rows.count)"
        let hint = searching ? "enter keep · esc cancel · ^n ^p move"
            : visualAnchor != nil ? "d x to bin · esc cancel"
            : "h esc back · l open · / search · s sort · v select · x bin · u undo"
        let right = NSMutableAttributedString(string: hint + "   ", attributes: style.attrs(0.25, small: true))
        if let count { right.append(NSAttributedString(string: "\(count)   ", attributes: style.attrs(0.9, bold: true))) }
        right.append(NSAttributedString(string: pos, attributes: style.attrs(0.55)))
        right.draw(at: CGPoint(x: bounds.width - pad - right.size().width, y: y))
    }

    // MARK: Folders

    /// Lists `folder` off the main thread (a big or slow folder never blocks), then selects
    /// `select` if it's there.
    func load(_ folder: URL, select: URL?) {
        dir = folder
        if !Self.isInside(trail, folder) { trail = folder }
        Recents.lastFolder = folder
        query = ""
        searching = false
        endVisual()
        count = nil
        loading = true
        loadGeneration += 1
        let gen = loadGeneration
        needsLayout = true
        needsDisplay = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let listed = BrowserItem.list(folder)
            DispatchQueue.main.async {
                guard let self, gen == self.loadGeneration else { return }
                self.loading = false
                self.endVisual()   // a selection started on the old rows means nothing on the new ones
                self.preview.forget()
                self.list.forget()
                self.listed = listed != nil
                self.items = self.sort.apply(listed ?? [])
                self.refilter(keep: select)
            }
        }
    }

    /// Rebuilds the shown rows from the query, keeping `keep` selected if it's still there,
    /// otherwise the best match.
    private func refilter(keep: URL?) {
        var rows: [ListView.Row] = []
        for (i, item) in items.enumerated() {
            if let m = Fuzzy.match(query, item.name) { rows.append(ListView.Row(index: i, match: m)) }
        }
        if !query.isEmpty {
            rows.sort { $0.match.score != $1.match.score ? $0.match.score > $1.match.score : $0.index < $1.index }
        }
        let at = keep.flatMap { k in
            rows.firstIndex { items[$0.index].url == k } ?? rows.firstIndex { Self.sameFile(items[$0.index].url, k) }
        } ?? 0
        list.set(rows, selected: at)
        selectionChanged()
    }

    /// Whether two paths name the same entry of the same folder. Listing /tmp/x gives
    /// /private/tmp/x/..., so comparing the URLs alone isn't enough.
    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        func folder(_ u: URL) -> String { u.deletingLastPathComponent().resolvingSymlinksInPath().path }
        return a.lastPathComponent == b.lastPathComponent && folder(a) == folder(b)
    }

    var selectedItem: BrowserItem? {
        list.rows.indices.contains(list.selected) ? items[list.rows[list.selected].index] : nil
    }

    func selectionChanged() {
        if let a = visualAnchor {
            list.marked = min(a, list.selected)...max(a, list.selected)
        }
        preview.show(selectedItem, neighbours: [list.selected + 1, list.selected - 1].compactMap {
            list.rows.indices.contains($0) ? items[list.rows[$0].index] : nil
        })
        needsDisplay = true
    }

    /// The recent folders other than this one; '1 to '9 pick from this list.
    private var shownRecents: [URL] { Recents.folders.filter { $0.path != dir.path } }

    func openSelected() {
        guard !loading, let item = selectedItem else { return }
        if item.isFolder { load(item.url, select: nil) } else { viewer?.open([item.url], fromBrowser: true) }
    }

    func up() {
        let parent = dir.deletingLastPathComponent()
        guard parent.path != dir.path else { return }
        load(parent, select: dir)
    }

    @objc private func scrolled() { list.visibleChanged() }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let m = event.modifierFlags.intersection([.command, .control, .option])
        let chars = KeyChord.characters(event) ?? ""
        if searching { searchKey(event, m, chars); return }
        if m.contains(.command) || m.contains(.option) { super.keyDown(with: event); return }
        if message != nil { message = nil; needsDisplay = true }
        let wasG = pendingG, wasD = pendingD, wasMark = pendingMark, wasSort = pendingSort
        pendingG = false
        pendingSort = false
        pendingD = false
        pendingMark = false
        // A count: 1–9 starts one, 0 continues it (a lone 0 isn't a count, as in vim).
        // After a d or g that went nowhere it starts afresh, so "2d3dd" takes 3 rows, not 23.
        let typed = wasD || wasG ? nil : count
        if m.isEmpty, !wasMark, !wasSort, let digit = Int(chars), chars.count == 1, digit > 0 || typed != nil {
            count = min(99_999, (typed ?? 0) * 10 + digit)
            needsDisplay = true
            return
        }
        let n = count ?? 1
        let counted = count
        count = nil
        needsDisplay = true
        if m == .control {
            let half = max(1, list.visibleRows / 2)
            switch chars {
            case "d": list.move(by: half * n)
            case "u": list.move(by: -half * n)
            case "f": list.move(by: list.visibleRows * n)
            case "b": list.move(by: -list.visibleRows * n)
            case "n", "j": step(by: n)
            case "p", "k": step(by: -n)
            default: super.keyDown(with: event)
            }
            return
        }
        if wasSort {   // s then a letter: how to sort
            if let c = chars.first, let k = SortOrder.Key.allCases.first(where: { $0.letter == c }) {
                setSort(sort.picking(k))
            }
            return
        }
        if wasMark {   // '1 to '9: a recent folder
            if let k = Int(chars), shownRecents.indices.contains(k - 1) { load(shownRecents[k - 1], select: nil) }
            return
        }
        switch (event.keyCode, chars) {
        case (_, "g"):
            if wasG { list.select((counted ?? 1) - 1) } else { pendingG = true; count = counted }
        case (125, _), (_, "j"): step(by: n)
        case (126, _), (_, "k"): step(by: -n)
        case (_, "G"): list.select(counted.map { $0 - 1 } ?? list.rows.count - 1)
        case (_, "v"), (_, "V"):
            if visualAnchor == nil { startVisual() } else { endVisual() }
        case (_, "x"), (_, "X"):
            trash(visualAnchor != nil ? visualRows : cursorRows(n))
        case (_, "d"):
            if visualAnchor != nil { trash(visualRows) }
            else if wasD { trash(cursorRows(n)) }
            else { pendingD = true; count = counted }
        case (_, "D"): trash(visualAnchor != nil ? visualRows : cursorRows(n))
        case (_, "u"): undoTrash()
        case (_, "'"): pendingMark = true
        case (_, "s"): pendingSort = true
        case (_, "S"): setSort(sort.picking(sort.key))
        case (36, _), (76, _), (49, _), (124, _), (_, "l"): endVisual(); openSelected()
        case (123, _), (51, _), (_, "h"), (_, "-"): up()
        case (_, "/"): endVisual(); startSearch()
        case (53, _):   // esc leaves visual mode, then clears a kept filter, then goes back a folder
            if visualAnchor != nil {
                endVisual()
            } else if !query.isEmpty {
                let keep = selectedItem?.url
                query = ""
                refilter(keep: keep)
            } else {
                up()
            }
        case (_, "~"): load(FileManager.default.homeDirectoryForCurrentUser, select: nil)
        case (_, ","): viewer?.perform(.settings)
        default:
            // A plain key set to close or quit works here too.
            if viewer?.handleKey(event) != true { super.keyDown(with: event) }
        }
    }

    // MARK: Sorting

    func setSort(_ new: SortOrder) {
        endVisual()   // the same rows would be different images afterwards
        sort = new
        SortOrder.current = new
        let keep = selectedItem?.url
        items = new.apply(items)
        refilter(keep: keep)
        message = "sorted by " + new.label
    }

    // MARK: Visual mode and the Bin

    /// j and k wrap around the ends, except in visual mode: there, one step past the last row
    /// would select everything back to the first.
    private func step(by d: Int) {
        if visualAnchor == nil { list.step(by: d) } else { list.move(by: d) }
    }

    private func startVisual() {
        guard !list.rows.isEmpty else { return }
        visualAnchor = list.selected
        list.marked = list.selected...list.selected
    }

    private func endVisual() {
        guard visualAnchor != nil else { return }
        visualAnchor = nil
        list.marked = nil
        needsDisplay = true
    }

    private var visualRows: ClosedRange<Int> {
        let a = visualAnchor ?? list.selected
        return min(a, list.selected)...max(a, list.selected)
    }

    /// `n` rows from the cursor down, as `3x` or `3dd` take in vim.
    private func cursorRows(_ n: Int) -> ClosedRange<Int> {
        list.selected...max(list.selected, min(list.rows.count - 1, list.selected + max(1, n) - 1))
    }

    /// Moves the images in `rows` to the Bin (folders are left alone), keeping the cursor in place.
    private func trash(_ rows: ClosedRange<Int>) {
        endVisual()
        guard !loading else { message = "still reading the folder"; return }
        guard !list.rows.isEmpty, rows.lowerBound >= 0, rows.upperBound < list.rows.count else { return }
        let picked = rows.map { items[list.rows[$0].index] }
        let files = picked.filter { !$0.isFolder }.map(\.url)
        guard !files.isEmpty else { message = "only images go to the Bin, not folders"; return }
        let (moved, failed) = Trash.move(files)
        if !moved.isEmpty { Trash.batches.append(moved) }
        let gone = Set(moved.map(\.from))
        // Land on the first row after the range that's still there, else the one before.
        let after = list.rows[(rows.upperBound + 1)...].first { !gone.contains(items[$0.index].url) }
        let before = list.rows[..<rows.lowerBound].last
        let keep = (after ?? before).map { items[$0.index].url }
        items.removeAll { gone.contains($0.url) }
        refilter(keep: keep)
        var note = "\(moved.count) image\(moved.count == 1 ? "" : "s") moved to the Bin"
        if !moved.isEmpty { note += " · u undo" }
        if !failed.isEmpty { note += " · \(failed.count) couldn't be moved" }
        if files.count < picked.count { note += " · folders skipped" }
        message = note
    }

    private func undoTrash() {
        guard !Trash.batches.isEmpty else { message = "nothing to undo"; return }
        let (restored, stuck) = Trash.undo()
        var note = "\(restored.count) image\(restored.count == 1 ? "" : "s") put back"
        if let folder = restored.first?.deletingLastPathComponent(), folder.path != dir.path {
            note += " in \(folder.lastPathComponent)"
        }
        if stuck > 0 { note += " · \(stuck) couldn't be put back" }
        message = note
        if !restored.isEmpty { load(dir, select: restored.first) }
    }

    /// For the snapshot hooks: press keys as if from the keyboard ("v3jd").
    func press(_ keys: String) {
        for c in keys {
            let s = String(c)
            let code: UInt16 = s == "\u{1b}" ? 53 : 0
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: window?.windowNumber ?? 0, context: nil, characters: s,
                                        charactersIgnoringModifiers: s, isARepeat: false, keyCode: code) {
                keyDown(with: e)
            }
        }
    }

    private func startSearch() {
        beforeSearch = selectedItem?.url
        searching = true
        needsDisplay = true
    }

    private func searchKey(_ event: NSEvent, _ m: NSEvent.ModifierFlags, _ chars: String) {
        defer { needsDisplay = true }
        if m == .control {
            switch chars {
            case "n", "j": list.step(by: 1)
            case "p", "k": list.step(by: -1)
            case "u": query = ""; refilter(keep: nil)
            case "w": deleteWord()
            default: break
            }
            return
        }
        // The usual Mac text keys: option+backspace deletes a word, cmd+backspace the whole query.
        if event.keyCode == 51, m == .option { deleteWord(); return }
        if event.keyCode == 51, m == .command { query = ""; refilter(keep: nil); return }
        guard !m.contains(.command), !m.contains(.option) else { return }
        switch event.keyCode {
        case 53:   // esc: back to how it was
            searching = false
            query = ""
            refilter(keep: beforeSearch)
        case 36, 76:   // enter: keep the filter; a single match opens straight away
            searching = false
            if list.rows.count == 1 { openSelected() }
        case 51:
            if query.isEmpty { searching = false } else { query.removeLast(); refilter(keep: nil) }
        case 125: list.step(by: 1)
        case 126: list.step(by: -1)
        default:
            // Arrows, F-keys and the like arrive as private-use characters; never type those.
            guard event.specialKey == nil, let c = event.characters, !c.isEmpty,
                  c.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return }
            query += c
            refilter(keep: nil)
        }
    }

    private func deleteWord() {
        var q = query
        while q.last == " " { q.removeLast() }
        while let c = q.last, c.isLetter || c.isNumber { q.removeLast() }
        if q == query, !q.isEmpty { q.removeLast() }
        query = q
        refilter(keep: nil)
    }

    /// For the snapshot hooks: type a search as if from the keyboard.
    func typeSearch(_ text: String) {
        startSearch()
        query = text
        refilter(keep: nil)
        searching = false
    }
}

/// The file list. Draws only the rows on screen; image sizes are read lazily from file headers.
final class ListView: NSView {
    struct Row { let index: Int; let match: Fuzzy.Match }

    weak var browser: BrowserView?
    var style = BrowserStyle()
    private(set) var rows: [Row] = []
    private(set) var selected = 0
    /// Rows picked in visual mode.
    var marked: ClosedRange<Int>? { didSet { if marked != oldValue { needsDisplay = true } } }

    /// Drops the sizes read so far, in case files changed on disk.
    func forget() {
        pending.values.forEach { $0.cancel() }
        pending = [:]
        dims = [:]
    }

    private var dims: [URL: CGSize] = [:]
    private var pending: [URL: Operation] = [:]
    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .utility
        return q
    }()

    override var isFlipped: Bool { true }

    var visibleRows: Int { max(1, Int(visibleRect.height / style.row)) }

    func set(_ new: [Row], selected at: Int) {
        rows = new
        selected = new.isEmpty ? 0 : min(max(0, at), new.count - 1)
        relayout(width: frame.width)
        scrollToSelection()
        needsDisplay = true
    }

    func relayout(width: CGFloat) {
        let h = max(CGFloat(rows.count) * style.row, superview?.bounds.height ?? 0)
        if frame.size != CGSize(width: width, height: h) { setFrameSize(CGSize(width: width, height: h)) }
        needsDisplay = true
    }

    private func rect(_ i: Int) -> CGRect { CGRect(x: 0, y: CGFloat(i) * style.row, width: bounds.width, height: style.row) }

    func select(_ i: Int) {
        guard !rows.isEmpty else { return }
        let new = min(max(0, i), rows.count - 1)
        guard new != selected else { return }
        setNeedsDisplay(rect(selected))
        selected = new
        setNeedsDisplay(rect(selected))
        scrollToSelection()
        browser?.selectionChanged()
    }

    func move(by d: Int) { select(selected + d) }

    /// One step at a time, wrapping past either end (j on the last row goes to the first).
    func step(by d: Int) {
        guard !rows.isEmpty else { return }
        let n = rows.count
        select(((selected + d) % n + n) % n)
    }

    func scrollToSelection() {
        guard rows.indices.contains(selected) else { scroll(.zero); return }
        // Keep a few rows of context above and below, like vim's scrolloff.
        scrollToVisible(rect(selected).insetBy(dx: 0, dy: -style.row * 3))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(browser)
        let i = Int(convert(event.locationInWindow, from: nil).y / style.row)
        guard rows.indices.contains(i) else { return }
        select(i)
        if event.clickCount == 2 { browser?.openSelected() }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func visibleChanged() {
        guard let items = browser?.items else { return }
        let r = visibleRect
        let range = max(0, Int(r.minY / style.row))..<max(0, Int(r.maxY / style.row) + 1)
        let keep = Set(range.compactMap { rows.indices.contains($0) ? items[rows[$0].index].url : nil })
        for (url, op) in pending where !keep.contains(url) { op.cancel(); pending[url] = nil }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let items = browser?.items else { return }
        let cw = style.charWidth
        // Columns from the right: date, file size, pixel size; dropped when the list is narrow.
        let dateW = cw * 10, sizeW = cw * 6, dimsW = cw * 11, gap = cw * 2
        let showDate = bounds.width > cw * 64, showDims = bounds.width > cw * 44
        var right = bounds.width - 8
        let dateX = right - dateW
        if showDate { right = dateX - gap }
        let sizeX = right - sizeW
        right = sizeX - gap
        let dimsX = right - dimsW
        if showDims { right = dimsX - gap }
        let nameW = right - 8

        let first = max(0, Int(dirtyRect.minY / style.row)), last = min(rows.count, Int(dirtyRect.maxY / style.row) + 1)
        guard first < last else { return }
        let rightPara = NSMutableParagraphStyle()
        rightPara.alignment = .right
        let namePara = NSMutableParagraphStyle()
        namePara.lineBreakMode = .byTruncatingMiddle
        for i in first..<last {
            let r = rect(i)
            let item = items[rows[i].index]
            if let marked, marked.contains(i) {
                style.fg.withAlphaComponent(i == selected ? 0.24 : 0.16).setFill()
                NSBezierPath(rect: r).fill()
            } else if i == selected {
                style.fg.withAlphaComponent(0.12).setFill()
                NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            }
            let ty = r.minY + 2
            let name = NSMutableAttributedString(string: item.name + (item.isFolder ? "/" : ""),
                                                 attributes: style.attrs(item.isFolder ? 0.95 : 0.78, bold: item.isFolder))
            // Positions count Characters; map them to UTF-16 ranges for the attributed string.
            let chars = Array(item.name)
            var offsets: [Int] = []
            var o = 0
            for c in chars { offsets.append(o); o += c.utf16.count }
            for p in rows[i].match.positions where p < chars.count {
                name.addAttributes([.foregroundColor: style.fg, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                    .font: style.bold], range: NSRange(location: offsets[p], length: chars[p].utf16.count))
            }
            name.addAttribute(.paragraphStyle, value: namePara, range: NSRange(location: 0, length: name.length))
            name.draw(with: CGRect(x: 8, y: ty, width: nameW, height: style.row), options: [.usesLineFragmentOrigin])

            func col(_ s: String, _ x: CGFloat, _ w: CGFloat, _ a: CGFloat) {
                var at = style.attrs(a)
                at[.paragraphStyle] = rightPara
                (s as NSString).draw(with: CGRect(x: x, y: ty, width: w, height: style.row),
                                     options: [.usesLineFragmentOrigin], attributes: at)
            }
            if showDate { col(Format.date(item.modified), dateX, dateW, 0.32) }
            if !item.isFolder {
                col(Format.size(item.size), sizeX, sizeW, 0.45)
                if showDims { col(Format.dims(dimensions(item.url)), dimsX, dimsW, 0.45) }
            }
        }
    }

    /// The image's pixel size, read from its header in the background; nil until then.
    private func dimensions(_ url: URL) -> CGSize? {
        if let d = dims[url] { return d }
        guard pending[url] == nil else { return nil }
        let op = BlockOperation()
        op.addExecutionBlock { [weak self, weak op] in
            guard let op, !op.isCancelled else { return }
            let size = Self.headerSize(url)
            DispatchQueue.main.async {
                guard let self, self.pending[url] === op else { return }
                self.pending[url] = nil
                self.dims[url] = size ?? .zero
                if let i = self.rows.firstIndex(where: { self.browser?.items[$0.index].url == url }) {
                    self.setNeedsDisplay(self.rect(i))
                }
            }
        }
        pending[url] = op
        Self.queue.addOperation(op)
        return nil
    }

    static func headerSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let o = p[kCGImagePropertyOrientation] as? Int ?? 1
        return o >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }
}

/// The large preview of the selected image, with its details underneath. A folder shows
/// what's in it instead.
final class PreviewView: NSView {
    weak var browser: BrowserView?
    var style = BrowserStyle()
    private var item: BrowserItem?
    private var decoded: Decoded?
    private var folderList: [BrowserItem]?
    private var generation = 0

    private let cache = NSCache<NSURL, Decoded>()
    private var pending: [URL: Operation] = [:]
    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .userInitiated
        return q
    }()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        cache.countLimit = 24
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Drops the decoded previews, in case files changed on disk.
    func forget() {
        pending.values.forEach { $0.cancel() }
        pending = [:]
        cache.removeAllObjects()
    }

    private var maxPixel: Int {
        Int(max(bounds.width, bounds.height, 400) * (window?.backingScaleFactor ?? 2))
    }

    func show(_ new: BrowserItem?, neighbours: [BrowserItem]) {
        item = new
        generation += 1
        let gen = generation
        decoded = nil
        folderList = nil
        let wanted = Set(([new].compactMap { $0 } + neighbours).filter { !$0.isFolder }.map(\.url))
        for (url, op) in pending where !wanted.contains(url) { op.cancel(); pending[url] = nil }
        if let new {
            if new.isFolder {
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let inside = BrowserItem.list(new.url) ?? []
                    DispatchQueue.main.async {
                        guard let self, gen == self.generation else { return }
                        self.folderList = inside
                        self.needsDisplay = true
                    }
                }
            } else {
                decoded = cache.object(forKey: new.url as NSURL).flatMap { bigEnough($0) ? $0 : nil }
                if decoded == nil { request(new.url) }
            }
        }
        for n in neighbours where !n.isFolder && !(cache.object(forKey: n.url as NSURL).map(bigEnough) ?? false) {
            request(n.url)
        }
        needsDisplay = true
    }

    /// A cached preview decoded for a smaller pane (before the window grew) gets decoded again.
    private func bigEnough(_ d: Decoded) -> Bool {
        d.isFull || CGFloat(max(d.image.width, d.image.height)) >= CGFloat(maxPixel) * 0.9
    }

    override func setFrameSize(_ newSize: NSSize) {
        let grew = newSize.width > frame.width + 1 || newSize.height > frame.height + 1
        super.setFrameSize(newSize)
        if grew, let item, !item.isFolder, let d = decoded, !bigEnough(d) { request(item.url) }
    }

    private func request(_ url: URL) {
        guard pending[url] == nil else { return }
        let px = maxPixel
        let op = BlockOperation()
        op.addExecutionBlock { [weak self, weak op] in
            guard let op, !op.isCancelled else { return }
            let d = Decoded.decode(url, maxPixel: px)
            DispatchQueue.main.async {
                guard let self, self.pending[url] === op else { return }
                self.pending[url] = nil
                if let d { self.cache.setObject(d, forKey: url as NSURL) }
                if self.item?.url == url { self.decoded = d; self.needsDisplay = true }
            }
        }
        op.queuePriority = item?.url == url ? .veryHigh : .normal
        pending[url] = op
        Self.queue.addOperation(op)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let item else { return }
        let infoH: CGFloat = 42

        if item.isFolder {
            var y: CGFloat = 2
            let entries = folderList ?? []
            if folderList != nil && entries.isEmpty {
                ("empty" as NSString).draw(at: CGPoint(x: 0, y: y), withAttributes: style.attrs(0.35))
            }
            for e in entries {
                guard y + style.row <= bounds.height else { break }
                (e.name + (e.isFolder ? "/" : "") as NSString).draw(
                    at: CGPoint(x: 0, y: y), withAttributes: style.attrs(e.isFolder ? 0.6 : 0.42, bold: e.isFolder))
                y += style.row
            }
            return
        }

        let area = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - infoH))
        if let d = decoded {
            let img = d.image
            let px = CGSize(width: img.width, height: img.height)
            let backing = window?.backingScaleFactor ?? 2
            let fit = min(area.width / px.width, area.height / px.height)
            // Small images (pixel art, icons) scale up by whole screen pixels and stay sharp.
            let small = max(d.nativeSize.width, d.nativeSize.height) <= 512
            var s = fit
            if small, fit * backing >= 1 { s = floor(fit * backing) / backing }
            let size = CGSize(width: px.width * s, height: px.height * s)
            let r = CGRect(x: area.minX + (area.width - size.width) / 2, y: area.minY + (area.height - size.height) / 2,
                           width: size.width, height: size.height)
            NSGraphicsContext.current?.imageInterpolation = small ? .none : .high
            NSImage(cgImage: img, size: size).draw(in: r, from: .zero, operation: .sourceOver, fraction: 1,
                                                   respectFlipped: true, hints: nil)
        }

        let details = [Format.dims(decoded?.nativeSize), Format.size(item.size), item.url.pathExtension.uppercased(),
                       Format.date(item.modified, time: true)]
            .filter { !$0.isEmpty }.joined(separator: "   ")
        (details as NSString).draw(at: CGPoint(x: 0, y: bounds.height - infoH + 8), withAttributes: style.attrs(0.6))
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingHead
        var a = style.attrs(0.3, small: true)
        a[.paragraphStyle] = para
        ((item.url.path as NSString).abbreviatingWithTildeInPath as NSString).draw(
            with: CGRect(x: 0, y: bounds.height - infoH + 25, width: bounds.width, height: 16),
            options: [.usesLineFragmentOrigin], attributes: a)
    }
}

/// Moving files to the Bin and back. Nothing is ever deleted outright.
enum Trash {
    struct Moved: Equatable { let from: URL; let to: URL }

    /// Every batch moved, newest last; `u` puts them back one at a time. Kept here because the
    /// browser goes away while an image is open; forgotten when the window closes.
    static var batches: [[Moved]] = []

    /// Puts back the newest batch it can. What can't go back (its place is taken, its folder is
    /// gone) is kept to try again, and doesn't stop older batches from being undone.
    static func undo() -> (restored: [URL], stuck: Int) {
        var stuck = 0
        for i in batches.indices.reversed() {
            let restored = restore(batches[i])
            batches[i].removeAll { restored.contains($0.from) }
            stuck += batches[i].count
            if !restored.isEmpty {
                if batches[i].isEmpty { batches.remove(at: i) }
                return (restored, stuck)
            }
        }
        return ([], stuck)
    }

    static func move(_ urls: [URL]) -> (moved: [Moved], failed: [URL]) {
        var moved: [Moved] = [], failed: [URL] = []
        for url in urls {
            var result: NSURL?
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: &result)
                if let to = result as URL? { moved.append(Moved(from: url, to: to)) }
            } catch {
                failed.append(url)
            }
        }
        return (moved, failed)
    }

    /// Puts files back where they were; skips any whose old place is taken. Returns their old paths.
    static func restore(_ moved: [Moved]) -> [URL] {
        moved.compactMap { m in
            guard !FileManager.default.fileExists(atPath: m.from.path),
                  (try? FileManager.default.moveItem(at: m.to, to: m.from)) != nil else { return nil }
            return m.from
        }
    }
}
