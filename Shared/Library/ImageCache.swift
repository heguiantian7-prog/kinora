import AVFoundation
import CryptoKit
import ImageIO
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// ポスター・背景画像（TMDB）と動画サムネイルのキャッシュ（メモリ + ディスク）
actor ImageCache {
    static let shared = ImageCache()

    private let memory = NSCache<NSString, PlatformImage>()
    private var inflight: [String: Task<PlatformImage?, Never>] = [:]
    private var failedThumbs = Set<String>()
    private let imageDir: URL
    private let thumbDir: URL

    init() {
        let base = URL.cachesDirectory.appending(path: "Kinora", directoryHint: .isDirectory)
        imageDir = base.appending(path: "images", directoryHint: .isDirectory)
        thumbDir = base.appending(path: "thumbs", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: imageDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: thumbDir, withIntermediateDirectories: true)
        memory.totalCostLimit = 120 << 20
    }

    private static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - リモート画像

    func image(url: URL, maxPixel: Int) async -> PlatformImage? {
        let key = "\(url.absoluteString)#\(maxPixel)"
        if let img = memory.object(forKey: key as NSString) { return img }
        if let t = inflight[key] { return await t.value }
        let file = imageDir.appending(path: Self.hash(url.absoluteString))
        let task = Task<PlatformImage?, Never>.detached(priority: .userInitiated) {
            var data = try? Data(contentsOf: file)
            if data == nil, let (d, r) = try? await URLSession.shared.data(from: url),
               (r as? HTTPURLResponse)?.statusCode == 200 {
                try? d.write(to: file, options: .atomic)
                data = d
            }
            guard let data else { return nil }
            return Self.downsample(data, maxPixel: maxPixel)
        }
        inflight[key] = task
        let img = await task.value
        inflight[key] = nil
        if let img { memory.setObject(img, forKey: key as NSString, cost: img.pixelCount * 4) }
        return img
    }

    nonisolated static func downsample(_ data: Data, maxPixel: Int) -> PlatformImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return PlatformImage.make(cgImage: cg)
    }

    // MARK: - 動画サムネイル

    func thumbnail(for item: MediaItem, media: ResolvedMedia?) async -> PlatformImage? {
        let key = "thumb:" + item.id
        if let img = memory.object(forKey: key as NSString) { return img }
        if failedThumbs.contains(item.id) { return nil }
        if let t = inflight[key] { return await t.value }
        let file = thumbDir.appending(path: Self.hash(item.id) + ".jpg")

        let task = Task<PlatformImage?, Never>.detached(priority: .utility) {
            if let data = try? Data(contentsOf: file), let img = PlatformImage(data: data) { return img }
            if Task.isCancelled { return nil }
            guard let media else { return nil }
            let cg = await Self.generate(item: item, media: media)
            guard let cg else { return nil }
            let img = PlatformImage.make(cgImage: cg)
            if let jpeg = img.jpeg(quality: 0.8) { try? jpeg.write(to: file, options: .atomic) }
            return img
        }
        inflight[key] = task
        let img = await task.value
        inflight[key] = nil
        if let img {
            memory.setObject(img, forKey: key as NSString, cost: img.pixelCount * 4)
        } else {
            failedThumbs.insert(item.id)
        }
        return img
    }

    func removeThumbnail(for id: String) {
        memory.removeObject(forKey: ("thumb:" + id) as NSString)
        try? FileManager.default.removeItem(at: thumbDir.appending(path: Self.hash(id) + ".jpg"))
        failedThumbs.remove(id)
    }

    func clearAll() {
        memory.removeAllObjects()
        failedThumbs.removeAll()
        for dir in [imageDir, thumbDir] {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func diskUsage() -> Int64 {
        var total: Int64 = 0
        for dir in [imageDir, thumbDir] {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            for f in files { total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
        return total
    }

    private static func generate(item: MediaItem, media: ResolvedMedia) async -> CGImage? {
        let duration = item.format?.duration ?? 0
        let seekSeconds = duration > 0 ? min(duration * 0.15, 600) : 10
        let native = item.format?.isNativelyPlayable ?? ["MP4", "M4V", "MOV"].contains(MediaProbe.containerName(for: item.fileName))
        if native && !media.vlcOnly {
            let asset = AVURLAsset(url: media.url, options: media.avAssetOptions)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 640, height: 640)
            gen.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
            if let (img, _) = try? await gen.image(at: CMTime(seconds: seekSeconds, preferredTimescale: 600)) { return img }
        }
        #if os(macOS)
        // VLCKit 3.6 の VLCMediaThumbnailer は AV1 でタイムアウトするため、ローカル AV1 は先に ffmpeg で抽出する
        if media.url.isFileURL, item.format?.videoCodec == "AV1",
           let img = await generateWithFFmpeg(url: media.url, at: seekSeconds) {
            return img
        }
        #endif
        if VLCSupport.isAvailable, let img = await VLCSupport.thumbnail(media) {
            return img
        }
        #if os(macOS)
        if media.url.isFileURL {
            return await generateWithFFmpeg(url: media.url, at: seekSeconds)
        }
        #endif
        return nil
    }

    #if os(macOS)
    private static let ffmpegPath: String? = {
        var candidates = [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/opt/local/bin/ffmpeg",
            "/usr/bin/ffmpeg",
        ]
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":") where !dir.isEmpty {
                candidates.append(String(dir) + "/ffmpeg")
            }
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    private static func generateWithFFmpeg(url: URL, at seconds: Double) async -> CGImage? {
        guard let bin = ffmpegPath else { return nil }
        return await Task.detached(priority: .utility) { () -> CGImage? in
            for t in [seconds, 0.0] {
                if let cg = runFFmpeg(bin: bin, path: url.path, seconds: t) { return cg }
                if t == 0 { break }
            }
            return nil
        }.value
    }

    private static func runFFmpeg(bin: String, path: String, seconds: Double) -> CGImage? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = [
            "-v", "error",
            "-ss", String(format: "%.2f", max(0, seconds)),
            "-i", path,
            "-frames:v", "1",
            "-vf", "scale=min(640\\,iw):-2",
            "-q:v", "4",
            "-f", "image2pipe",
            "-vcodec", "mjpeg",
            "pipe:1",
        ]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            return nil
        }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .seconds(10), execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        guard p.terminationStatus == 0, !data.isEmpty,
              let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return cg
    }
    #endif
}
