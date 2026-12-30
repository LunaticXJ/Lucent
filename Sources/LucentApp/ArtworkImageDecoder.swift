import Foundation
import ImageIO
import CoreImage

/// Bucket requests by rendered pixels so resizing a window doesn't create a cache entry per point.
enum ArtworkSize {
    static let pixelBudget = 4096 * 2304

    static func card(_ points: CGFloat, scale: CGFloat) -> Int {
        let pixels = points * scale
        return [240, 350, 500, 600, 780, 960, 1280].first { CGFloat($0) >= pixels } ?? 1280
    }

    static func hero(width: CGFloat, height: CGFloat, scale: CGFloat) -> Int {
        let pixels = max(width, height * 16 / 9) * scale
        return [780, 1280, 1600, 1920, 2560, 3200, 3840].first { CGFloat($0) >= pixels } ?? 4096
    }

    static func backdropTarget(width: CGFloat, height: CGFloat, scale: CGFloat) -> CGSize {
        #if os(iOS)
        return CGSize(width: (width * scale).rounded(), height: (height * scale).rounded())
        #else
        let pixels = CGFloat(hero(width: width, height: height, scale: scale))
        return CGSize(width: pixels, height: pixels * 9 / 16)
        #endif
    }

    static func tmdb(_ width: Int, backdrop: Bool) -> String {
        if backdrop { return width <= 780 ? "w780" : width <= 1280 ? "w1280" : "original" }
        return width <= 342 ? "w342" : width <= 500 ? "w500" : width <= 780 ? "w780" : "original"
    }
}

// A server-generated JPEG can be complete but contain only the first few scanlines.
enum ResumeArtworkCheck {
    static func hasBlackTail(_ image: CGImage) -> Bool {
        guard image.width > image.height,
              let context = CGContext(data: nil, width: 48, height: 32, bitsPerComponent: 8,
                                      bytesPerRow: 48, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let samples = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 48, height: 32))
        // CGContext's first row is the top of this unflipped image.
        let pixels = UnsafeBufferPointer(start: samples, count: 48 * 32)
        return pixels.suffix(48 * 18).allSatisfy { $0 <= 2 }
            && pixels.prefix(48 * 14).lazy.filter { $0 > 32 }.prefix(24).count == 24
    }
}

@MainActor
enum ArtworkImageDecoder {
    private static let cache: NSCache<NSString, LucentPlatformImage> = {
        let cache = NSCache<NSString, LucentPlatformImage>()
        // Decoded hero-scale bitmaps cost ~32MB each (8MP × 4 bytes). A 64MB budget
        // only holds about two of them, so swipe neighbors keep evicting each other
        // and every revisit re-decodes, flashing the placeholder between slides.
        cache.totalCostLimit = 256 * 1024 * 1024
        cache.countLimit = 100
        return cache
    }()
    private static var decoding: [String: Task<CGImage?, Never>] = [:]
    private static var generation = 0
    private static func variantKey(_ key: String, _ maximumPixelSize: Int, _ target: CGSize?, _ budget: Int) -> String {
        guard let target else { return "\(key)|\(maximumPixelSize)" }
        return "\(key)|fill|\(Int(target.width.rounded(.up)))x\(Int(target.height.rounded(.up)))|\(budget)|\(maximumPixelSize)"
    }
    static func cachedImage(key: String, maximumPixelSize: Int, targetPixelSize: CGSize? = nil, maximumDecodedPixels: Int = ArtworkSize.pixelBudget) -> LucentPlatformImage? {
        cache.object(forKey: variantKey(key, maximumPixelSize, targetPixelSize, maximumDecodedPixels) as NSString)
    }
    static func image(data: Data, key: String, maximumPixelSize: Int, targetPixelSize: CGSize? = nil, maximumDecodedPixels: Int = ArtworkSize.pixelBudget, checkResumeArtwork: Bool = false) async -> LucentPlatformImage? {
        let cacheKey = variantKey(key, maximumPixelSize, targetPixelSize, maximumDecodedPixels) as NSString
        if let image = cache.object(forKey: cacheKey) { return image }
        let taskKey = cacheKey as String
        let epoch = generation
        let task = decoding[taskKey] ?? Task.detached(priority: .utility) {
            do { try await ArtworkWorkGate.decoding.acquire() } catch { return Optional<CGImage>.none }
            defer { Task { await ArtworkWorkGate.decoding.release() } }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return Optional<CGImage>.none }
            var limit = max(64, maximumPixelSize)
            if let targetPixelSize,
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let rawWidth = properties[kCGImagePropertyPixelWidth] as? NSNumber,
               let rawHeight = properties[kCGImagePropertyPixelHeight] as? NSNumber {
                let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
                let rotated = (5...8).contains(orientation)
                let w = rotated ? rawHeight.doubleValue : rawWidth.doubleValue
                let h = rotated ? rawWidth.doubleValue : rawHeight.doubleValue
                if w > 0, h > 0 {
                    let fillScale = max(targetPixelSize.width / w, targetPixelSize.height / h)
                    let memoryScale = sqrt(Double(maximumDecodedPixels) / (w * h))
                    let scale = min(1, fillScale, memoryScale, Double(maximumPixelSize) / max(w, h))
                    limit = max(1, Int((max(w, h) * scale).rounded(.down)))
                }
            }
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: limit,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
            if checkResumeArtwork, let thumbnail, ResumeArtworkCheck.hasBlackTail(thumbnail) { return nil }
            return thumbnail
        }
        decoding[taskKey] = task
        let decoded = await task.value
        if generation == epoch { decoding[taskKey] = nil }
        guard let decoded, !Task.isCancelled else { return nil }
        if let existing = cache.object(forKey: cacheKey) { return existing }
        #if os(macOS)
        let image = LucentPlatformImage(cgImage: decoded, size: .zero)
        #else
        let image = LucentPlatformImage(cgImage: decoded)
        #endif
        if generation == epoch { cache.setObject(image, forKey: cacheKey, cost: decoded.bytesPerRow * decoded.height) }
        return image
    }
    private static let blurContext = CIContext(options: [.cacheIntermediates: false])
    private static let softened = NSMapTable<LucentPlatformImage, LucentPlatformImage>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    /// Prepare the decorative blur once at thumbnail resolution, outside the render loop.
    static func softenedImage(_ image: LucentPlatformImage) async -> LucentPlatformImage? {
        if let cached = softened.object(forKey: image) { return cached }
        #if os(macOS)
        guard let original = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        #else
        guard let original = image.cgImage else { return nil }
        #endif
        let context = blurContext
        let epoch = generation
        let result = await Task.detached(priority: .utility) {
            #if os(tvOS)
            let thumbnailLimit: CGFloat = 320
            let blurFraction: CGFloat = 42 / 1920
            #elseif os(macOS)
            let thumbnailLimit: CGFloat = 320
            let blurFraction: CGFloat = 42 / 1280
            #else
            let thumbnailLimit: CGFloat = 192
            let blurFraction: CGFloat = 0.068
            #endif
            let scale = min(1, thumbnailLimit / CGFloat(max(original.width, original.height)))
            let input = CIImage(cgImage: original).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: input.extent.width * blurFraction)
                .cropped(to: input.extent)
            return context.createCGImage(blurred, from: input.extent)
        }.value
        guard !Task.isCancelled, let result else { return nil }
        if let cached = softened.object(forKey: image) { return cached }
        #if os(macOS)
        let prepared = LucentPlatformImage(cgImage: result, size: image.size)
        #else
        let prepared = LucentPlatformImage(cgImage: result)
        #endif
        if generation == epoch { softened.setObject(prepared, forKey: image) }
        return prepared
    }
    static func clear() {
        generation &+= 1
        cache.removeAllObjects()
        decoding.removeAll()
        softened.removeAllObjects()
        blurContext.clearCaches()
    }
}
