import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A decoded image, either downsampled to roughly the screen size or at full resolution.
final class Decoded {
    let image: CGImage
    /// Pixel size of the original file, with EXIF rotation applied.
    let nativeSize: CGSize
    let isFull: Bool
    var cost: Int { image.bytesPerRow * image.height }

    init(image: CGImage, nativeSize: CGSize, isFull: Bool) {
        self.image = image; self.nativeSize = nativeSize; self.isFull = isFull
    }

    /// `maxPixel` nil decodes at full resolution.
    static func decode(_ url: URL, maxPixel: Int?) -> Decoded? {
        let srcOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts),
              CGImageSourceGetCount(src) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return rasterise(url, maxPixel: maxPixel) }

        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let native = orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        let longest = max(w, h)
        let full = maxPixel == nil || maxPixel! >= longest

        var image: CGImage?
        if full && orientation == 1 {
            // Exact decode: no resampling, so pixel art stays pixel-perfect.
            let opts = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            image = CGImageSourceCreateImageAtIndex(src, 0, opts)
        } else {
            let opts = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: full ? longest : maxPixel!,
            ] as CFDictionary
            image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts)
        }
        guard let image else { return nil }
        return Decoded(image: image, nativeSize: native, isFull: full)
    }

    /// Fallback for formats ImageIO can't read but AppKit can (SVG, PDF): draw once at screen size.
    private static func rasterise(_ url: URL, maxPixel: Int?) -> Decoded? {
        guard let ns = NSImage(contentsOf: url), ns.size.width > 0, ns.size.height > 0 else { return nil }
        let scale = CGFloat(maxPixel ?? 4096) / max(ns.size.width, ns.size.height)
        let w = max(1, Int(ns.size.width * scale)), h = max(1, Int(ns.size.height * scale))
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let g = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = g
        ns.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        guard let image = ctx.makeImage() else { return nil }
        return Decoded(image: image, nativeSize: CGSize(width: w, height: h), isFull: true)
    }
}

/// Decodes off the main thread and keeps a small LRU cache. All methods are main-thread only.
final class ImageStore {
    /// Longest side, in pixels, of the screen-sized decode.
    var fitPixels = 4096
    var byteLimit = 1 << 30
    var countLimit = 8

    private struct Entry { let stamp: Stamp; let decoded: Decoded; var tick: Int }
    private struct Stamp: Equatable { let mtime: TimeInterval; let size: Int }
    private struct Job { let op: Operation; var callbacks: [(Decoded?) -> Void] }

    private var cache: [URL: Entry] = [:]
    private var jobs: [URL: Job] = [:]
    private var jobIsFull: [URL: Bool] = [:]
    private var pinned = Set<URL>()
    private var tick = 0
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 2))
        q.qualityOfService = .userInitiated
        return q
    }()

    /// The file's change stamp, so an image regenerated on disk is never served stale.
    private func stamp(_ url: URL) -> Stamp? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return Stamp(mtime: TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9,
                     size: Int(st.st_size))
    }

    func cached(_ url: URL, full: Bool) -> Decoded? {
        guard let e = cache[url], e.decoded.isFull || !full, e.stamp == stamp(url) else { return nil }
        tick += 1
        cache[url]?.tick = tick
        return e.decoded
    }

    func request(_ url: URL, full: Bool, urgent: Bool, completion: ((Decoded?) -> Void)? = nil) {
        if let d = cached(url, full: full) { completion?(d); return }
        if var job = jobs[url], jobIsFull[url] == true || !full {
            if let completion { job.callbacks.append(completion) }
            if urgent { job.op.queuePriority = .veryHigh }
            jobs[url] = job
            return
        }
        jobs[url]?.op.cancel()
        let carried = jobs[url]?.callbacks ?? []
        let st = stamp(url)
        let maxPixel = full ? nil : fitPixels
        let op = BlockOperation()
        op.addExecutionBlock { [weak self, weak op] in
            guard let op, !op.isCancelled else { return }
            let decoded = Decoded.decode(url, maxPixel: maxPixel)
            DispatchQueue.main.async { self?.finish(url, op: op, stamp: st, decoded: decoded) }
        }
        op.queuePriority = urgent ? .veryHigh : .normal
        op.qualityOfService = urgent ? .userInteractive : .utility
        jobs[url] = Job(op: op, callbacks: carried + (completion.map { [$0] } ?? []))
        jobIsFull[url] = full
        queue.addOperation(op)
    }

    private func finish(_ url: URL, op: Operation, stamp: Stamp?, decoded: Decoded?) {
        guard let job = jobs[url], job.op === op else { return }
        jobs[url] = nil
        jobIsFull[url] = nil
        if let decoded, let stamp {
            tick += 1
            cache[url] = Entry(stamp: stamp, decoded: decoded, tick: tick)
            evict()
        }
        job.callbacks.forEach { $0(decoded) }
    }

    /// Declares which images matter now: queued work for anything else is dropped, and these
    /// are the last to be evicted.
    func pin(_ urls: Set<URL>) {
        pinned = urls
        for (url, job) in jobs where !urls.contains(url) {
            job.op.cancel()
            jobs[url] = nil
            jobIsFull[url] = nil
        }
        evict()
    }

    private func evict() {
        var bytes = cache.values.reduce(0) { $0 + $1.decoded.cost }
        let victims = cache.filter { !pinned.contains($0.key) }.sorted { $0.value.tick < $1.value.tick }
        var extra = cache.count - max(countLimit, pinned.count)
        for (url, e) in victims where extra > 0 || bytes > byteLimit {
            cache[url] = nil
            bytes -= e.decoded.cost
            extra -= 1
        }
    }

    func clear() {
        pin([])
        cache = [:]
    }
}

enum FileList {
    private static var known: [String: Bool] = [:]
    private static let lock = NSLock()

    static func isImage(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        lock.lock()
        defer { lock.unlock() }
        if let k = known[ext] { return k }
        let type = UTType(filenameExtension: ext)
        let ok = type.map { $0.conforms(to: .image) } ?? false
        known[ext] = ok
        return ok
    }

    static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    /// The images in a folder, in the browser's order.
    static func images(in dir: URL, order: SortOrder = .current) -> [URL] {
        if order != .default {
            return order.apply(BrowserItem.list(dir) ?? []).filter { !$0.isFolder }.map(\.url)
        }
        let items = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return items.filter(isImage).sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    /// Several files browse just those files, in the order given; folders expand to their images.
    static func expand(_ urls: [URL]) -> [URL] {
        urls.flatMap { isDirectory($0) ? images(in: $0) : [$0] }
    }
}
