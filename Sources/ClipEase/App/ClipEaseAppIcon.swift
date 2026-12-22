import AppKit

@MainActor
enum ClipEaseAppIcon {
    private static var baseImage: NSImage?
    private static var resizedImages: [String: NSImage] = [:]

    static func image(size: NSSize? = nil) -> NSImage {
        let baseImage: NSImage
        if let cached = self.baseImage {
            baseImage = cached
        } else {
            let loaded = Bundle.main.url(forResource: "ClipEase", withExtension: "icns")
                .flatMap(NSImage.init(contentsOf:))
                ?? NSApp.applicationIconImage
                ?? NSImage(size: NSSize(width: 512, height: 512))
            self.baseImage = loaded
            baseImage = loaded
        }

        guard let size else {
            return baseImage
        }

        let cacheKey = "\(size.width)x\(size.height)"
        if let cached = resizedImages[cacheKey] {
            return cached
        }
        let resized = baseImage.resized(to: size) ?? baseImage
        resizedImages[cacheKey] = resized
        return resized
    }

    static func statusBarImage(isPaused: Bool) -> NSImage {
        let imageSize = NSSize(width: 18, height: 18)
        let statusImage = NSImage(size: imageSize)
        statusImage.lockFocus()
        let rect = NSRect(origin: .zero, size: imageSize)
        let radius = nativeAppIconCornerRadius(for: imageSize)
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
        image(size: imageSize).draw(in: NSRect(origin: .zero, size: imageSize))

        if isPaused {
            let badgeRect = NSRect(x: 9.5, y: 0.5, width: 8, height: 8)
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: badgeRect).fill()

            NSColor.white.setFill()
            NSBezierPath(rect: NSRect(x: 12, y: 2.4, width: 1.1, height: 4.2)).fill()
            NSBezierPath(rect: NSRect(x: 14.1, y: 2.4, width: 1.1, height: 4.2)).fill()
        }

        statusImage.unlockFocus()

        return statusImage
    }

    nonisolated static func roundedImage(_ image: NSImage, size: NSSize? = nil, radius: CGFloat? = nil) -> NSImage {
        let targetSize = size ?? image.size
        guard targetSize.width > 0, targetSize.height > 0 else {
            return image
        }
        let targetRadius = radius ?? nativeAppIconCornerRadius(for: targetSize)
        // 小尺寸图标按 2x Retina 像素绘制；全程使用线程安全 CGContext，且不以 ObjectIdentifier 缓存避免堆地址复用串图。
        let scale: CGFloat = targetSize.width <= 32 ? 2 : 1
        let pixelWidth = max(1, Int(ceil(targetSize.width * scale)))
        let pixelHeight = max(1, Int(ceil(targetSize.height * scale)))
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: pixelWidth,
                  height: pixelHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return image
        }
        context.interpolationQuality = .high
        let drawRect = CGRect(x: 0, y: 0, width: CGFloat(pixelWidth), height: CGFloat(pixelHeight))
        let scaledRadius = min(targetRadius * scale, min(drawRect.width, drawRect.height) / 2)
        let clipPath = CGPath(
            roundedRect: drawRect,
            cornerWidth: scaledRadius,
            cornerHeight: scaledRadius,
            transform: nil
        )
        context.addPath(clipPath)
        context.clip()
        context.draw(cgImage, in: drawRect)
        guard let rendered = context.makeImage() else {
            return image
        }
        return NSImage(cgImage: rendered, size: targetSize)
    }

    nonisolated static func nativeAppIconCornerRadius(for size: NSSize) -> CGFloat {
        min(size.width, size.height) * 0.225
    }
}

private extension NSImage {
    func resized(to targetSize: NSSize) -> NSImage? {
        let image = NSImage(size: targetSize)
        image.lockFocus()
        draw(
            in: NSRect(origin: .zero, size: targetSize),
            from: NSRect(origin: .zero, size: size),
            operation: .copy,
            fraction: 1
        )
        image.unlockFocus()
        return image
    }
}
