import CoreImage
import Darwin
import ImageIO
import XCTest
@testable import UnderBlue

/// A large photo export with little free memory (docs/Verification.md, "Saving a 48 MP photo with less memory").
/// The test fills memory with random bytes until about UB_LOW_FREE_MB is free, then exports. A kill by the system ends
/// the run: xcodebuild then reports an unexpected exit. Copy the photo to Documents/cost-48 with `devicectl device copy to`.
/// UB_LOW_FULLSIZE=1 turns on the Labs full-size save. UB_LOW_FORMAT is jpeg or heic; UB_LOW_HDR=1 keeps HDR.
/// Without UB_LOW_FREE_MB the test is skipped.
final class LowMemoryExportTests: XCTestCase {
    /// Does reading a mapped file count toward the app's footprint on this device? Writes 512 MB, maps it, reads every page.
    func testMappedFileFootprint() throws {
        guard ProcessInfo.processInfo.environment["UB_MMAP_PROBE"] == "1" else { throw XCTSkip("UB_MMAP_PROBE is not set") }
        let mb = { (bytes: UInt64) in Double(bytes) / 1_048_576 }
        let length = 512 << 20
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mmap-probe")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        let handle = try FileHandle(forWritingTo: url)
        var chunk = Data(count: 32 << 20)
        chunk.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        for _ in 0..<16 { try handle.write(contentsOf: chunk) }
        try handle.synchronize(); try handle.close()
        print(String(format: "MMAP after write: footprint %.0f MB", mb(FootprintSampler.footprint())))
        let fd = open(url.path, O_RDONLY)
        defer { close(fd) }
        let map = try XCTUnwrap(mmap(nil, length, PROT_READ, MAP_FILE | MAP_SHARED, fd, 0))
        defer { munmap(map, length) }
        var sum: UInt64 = 0
        for offset in stride(from: 0, to: length, by: 16384) { sum &+= UInt64(map.load(fromByteOffset: offset, as: UInt8.self)) }
        print(String(format: "MMAP after reading every page: footprint %.0f MB (sum %llu)", mb(FootprintSampler.footprint()), sum))
        let data = NSData(bytesNoCopy: map, length: length, freeWhenDone: false) as Data
        let image = CIImage(bitmapData: data, bytesPerRow: 8192 * 8, size: CGSize(width: 8192, height: length / (8192 * 8)), format: .RGBAh, colorSpace: nil)
        var out = [UInt8](repeating: 0, count: 4)
        CIContext(options: [.useSoftwareRenderer: true]).render(image, toBitmap: &out, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        print(String(format: "MMAP after a CPU render of one pixel: footprint %.0f MB", mb(FootprintSampler.footprint())))
        let ctx = CIContext()
        ctx.render(image.cropped(to: CGRect(x: 0, y: 0, width: 8192, height: 512)), toBitmap: &out, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        print(String(format: "MMAP after a GPU render of one pixel: footprint %.0f MB, kernel peak %.0f MB", mb(FootprintSampler.footprint()), mb(FootprintSampler.kernelPeak())))
    }

    /// Same file, two other ways to hand it to Core Image. UB_MMAP_WAY: provider or cgimage.
    func testMappedFileSources() throws {
        let env = ProcessInfo.processInfo.environment
        guard let way = env["UB_MMAP_WAY"] else { throw XCTSkip("UB_MMAP_WAY is not set") }
        let mb = { (bytes: UInt64) in Double(bytes) / 1_048_576 }
        let w = 8192, h = 8192, rowBytes = w * 8, length = rowBytes * h
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mmap-probe2")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        let handle = try FileHandle(forWritingTo: url)
        let chunk = Data(count: 32 << 20)
        for _ in 0..<(length / chunk.count) { try handle.write(contentsOf: chunk) }
        try handle.synchronize(); try handle.close()
        let fd = open(url.path, O_RDONLY)
        defer { close(fd) }
        let map = try XCTUnwrap(mmap(nil, length, PROT_READ, MAP_FILE | MAP_SHARED, fd, 0))
        defer { munmap(map, length) }
        let data = NSData(bytesNoCopy: map, length: length, freeWhenDone: false) as Data
        let image: CIImage
        if way == "provider" {
            image = CIImage(imageProvider: MappedTilesProbe(data: data, rowBytes: rowBytes), size: w, h, format: .RGBAh, colorSpace: nil,
                            options: [.providerTileSize: 512])
        } else {
            let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
            let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
            let cg = try XCTUnwrap(CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: rowBytes,
                                           space: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, bitmapInfo: info, provider: provider,
                                           decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            image = CIImage(cgImage: cg)
        }
        print(String(format: "MMAP %@ start: footprint %.0f MB", way, mb(FootprintSampler.footprint())))
        for (name, ctx) in [("cpu", CIContext(options: [.useSoftwareRenderer: true])), ("gpu", CIContext())] {
            var out = [UInt8](repeating: 0, count: w * 4 * 256)
            ctx.render(image, toBitmap: &out, rowBytes: w * 4, bounds: CGRect(x: 0, y: 4096, width: w, height: 256), format: .RGBA8, colorSpace: nil)
            print(String(format: "MMAP %@ after a %@ render of one 256-row strip: footprint %.0f MB, kernel peak %.0f MB", way, name,
                         mb(FootprintSampler.footprint()), mb(FootprintSampler.kernelPeak())))
        }
    }

    /// Visual check on the device (16 Dec 2026). For each photo in UB_QA_FILES (comma-separated names in Documents/cost-48)
    /// it keeps three saves in Documents/qa: the normal save, the low-memory path at full size (strips forced), and a reduced
    /// save made with about UB_QA_FREE_MB free (default 1620). Format: .heic for HEIC sources, else .jpg; HDR kept.
    func testQualityPairs() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let list = env["UB_QA_FILES"] else { throw XCTSkip("UB_QA_FILES is not set") }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent("cost-48"), qa = documents.appendingPathComponent("qa")
        try? FileManager.default.removeItem(at: qa)
        try FileManager.default.createDirectory(at: qa, withIntermediateDirectories: true)
        let target = Int(env["UB_QA_FREE_MB"] ?? "1620") ?? 1620
        for name in list.split(separator: ",").map(String.init) {
            let url = folder.appendingPathComponent(name)
            let format: ExportOptions.PhotoFormat = url.pathExtension.lowercased() == "heic" ? .heic : .jpeg
            let processor = PhotoProcessor()
            var settings = FilterSettings()
            settings.analysis = try await processor.analyze(url)
            func keep(_ output: URL, _ tag: String) throws {
                let kept = qa.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)_\(tag).\(output.pathExtension)")
                try FileManager.default.copyItem(at: output, to: kept)
                TemporaryFiles.remove(output)
                print("QA kept \(kept.lastPathComponent)")
            }
            try keep(try await processor.export(url, settings: settings, keepHDR: true, format: format), "normal")
            await processor.clearCaches()
            // Strips at full size only when asked: at 48 MP they failed to allocate and the app was ended (16 Dec 2026).
            if env["UB_QA_STRIPS"] == "1" {
                try keep(try await FilterEngine.$stripPixels.withValue(PhotoProcessor.fullSizeStripPixels) {
                    try await processor.export(url, settings: settings, keepHDR: true, format: format)
                }, "strips")
                await processor.clearCaches()
            }
            // Free what the earlier saves keep first; otherwise the save itself frees it and has enough memory again.
            await processor.clearCaches()
            try await Task.sleep(for: .seconds(3))
            let chunk = 32 << 20
            var held: [UnsafeMutableRawPointer] = []
            while VideoExporter.availableMemoryBytes() > UInt64(target + 32) << 20, let block = malloc(chunk) {
                arc4random_buf(block, chunk); held.append(block)
            }
            print(String(format: "QA free before the reduced save: %.0f MB, held %d MB", Double(VideoExporter.availableMemoryBytes()) / 1_048_576, held.count * 32))
            let reduced = try await processor.export(url, settings: settings, keepHDR: true, format: format, minimumPixels: 0)
            held.forEach { free($0) }
            try keep(reduced, "reduced")
        }
    }

    func testExportWithLowFreeMemory() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let target = Int(env["UB_LOW_FREE_MB"] ?? "") else { throw XCTSkip("UB_LOW_FREE_MB is not set") }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent(env["UB_COST_DIR"] ?? "cost-48")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { ["jpg", "jpeg", "heic"].contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }
        let url = try XCTUnwrap(files.first { env["UB_LOW_FILE"].map($0.lastPathComponent.hasPrefix) ?? true })
        let defaults = UserDefaults.standard
        let fullSize = defaults.bool(forKey: PhotoProcessor.fullSizeKey)
        defaults.set(env["UB_LOW_FULLSIZE"] == "1", forKey: PhotoProcessor.fullSizeKey)
        defer { defaults.set(fullSize, forKey: PhotoProcessor.fullSizeKey) }

        let processor = PhotoProcessor()
        var settings = FilterSettings()
        settings.analysis = try await processor.analyze(url)
        print(String(format: "LOWMEM input headroom %.2f", try await processor.headroom(url)))
        let format: ExportOptions.PhotoFormat = env["UB_LOW_FORMAT"] == "heic" ? .heic : .jpeg
        let mib = { (bytes: UInt64) in Double(bytes) / 1_048_576 }
        // UB_LOW_WARM=1: a normal save first, as when a user saves two large photos in a row (16 Dec 2026).
        if env["UB_LOW_WARM"] == "1" {
            let first = try await processor.export(url, settings: settings, keepHDR: env["UB_LOW_HDR"] == "1", format: format, minimumPixels: 0)
            TemporaryFiles.remove(first)
            print(String(format: "LOWMEM warm save done: footprint %.0f MB, free %.0f MB, kernel peak %.0f MB", mib(FootprintSampler.footprint()),
                         mib(VideoExporter.availableMemoryBytes()), mib(FootprintSampler.kernelPeak())))
            await processor.clearCaches()
            try await Task.sleep(for: .seconds(Double(env["UB_LOW_WARM_WAIT"] ?? "3") ?? 3))
            print(String(format: "LOWMEM after clearing and waiting: footprint %.0f MB, free %.0f MB", mib(FootprintSampler.footprint()),
                         mib(VideoExporter.availableMemoryBytes())))
        }
        await processor.clearCaches()

        let chunk = 32 << 20
        var held: [UnsafeMutableRawPointer] = []
        defer { held.forEach { free($0) } }
        while VideoExporter.availableMemoryBytes() > UInt64(target + 32) << 20, let block = malloc(chunk) {
            arc4random_buf(block, chunk)
            held.append(block)
        }
        let mb = { (bytes: UInt64) in Double(bytes) / 1_048_576 }
        let notice = PhotoProcessor.reducedSize(for: url)
        print(String(format: "LOWMEM %@ fullSize %@: start free %.0f MB, footprint %.0f MB, notice %@", url.lastPathComponent,
                     env["UB_LOW_FULLSIZE"] == "1" ? "on" : "off", mb(VideoExporter.availableMemoryBytes()),
                     mb(FootprintSampler.footprint()), notice.map { "\($0.pixels) -> \($0.reduced) px" } ?? "none"))
        let sampler = FootprintSampler()
        sampler.begin()
        PhotoProcessor.mark = { name in
            let m = sampler.mark()
            print(String(format: "LOWMEM stage %@: peak %.0f, kernel peak %.0f, now %.0f, free %.0f MB", name, m.peak,
                         mb(FootprintSampler.kernelPeak()), m.now, mb(VideoExporter.availableMemoryBytes())))
            fflush(stdout)
        }
        defer { PhotoProcessor.mark = nil }
        let start = Date()
        let output = try await processor.export(url, settings: settings, keepHDR: env["UB_LOW_HDR"] == "1", format: format, minimumPixels: 0)
        let peak = sampler.end()
        defer { TemporaryFiles.remove(output) }
        let properties = CGImageSourceCreateWithURL(output as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
        let w = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0, h = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let headroom = CIImage(contentsOf: output, options: [.expandToHDR: true])?.contentHeadroom ?? 0
        print(String(format: "LOWMEM saved %dx%d (%.1f MP) %@ in %.1f s, peak +%.0f MB, kernel peak %.0f MB, headroom %.2f", w, h,
                     Double(w * h) / 1e6, output.pathExtension, Date().timeIntervalSince(start), peak, mb(FootprintSampler.kernelPeak()), headroom))
    }
}

/// Probe copy of a tile provider over mapped memory (testMappedFileSources).
final class MappedTilesProbe: NSObject, @unchecked Sendable {
    let data: Data, rowBytes: Int
    init(data: Data, rowBytes: Int) { self.data = data; self.rowBytes = rowBytes }
    override func provideImageData(_ target: UnsafeMutableRawPointer, bytesPerRow: Int, origin x: Int, _ y: Int,
                                   size width: Int, _ height: Int, userInfo info: Any?) {
        data.withUnsafeBytes { source in
            guard let base = source.baseAddress else { return }
            for row in 0..<height { memcpy(target + row * bytesPerRow, base + (y + row) * rowBytes + x * 8, width * 8) }
        }
    }
}
