import SwiftUI
import UIKit

/// A favicon's main colour, for tinting the tile it sits on. Grey, black and
/// white icons have none, so their tiles keep the theme's plain fill.
enum FaviconTint {
    /// Keyed by the icon's page address. A colourless icon stores `.clear`.
    private static let cache: NSCache<NSString, UIColor> = {
        let cache = NSCache<NSString, UIColor>()
        cache.countLimit = 200
        return cache
    }()

    /// The tint for the page's icon, loading the icon if needed.
    static func color(pageURL: String) async -> Color? {
        if let hit = cache.object(forKey: pageURL as NSString) {
            return hit == .clear ? nil : Color(uiColor: hit)
        }
        guard let image = await FaviconLoader.shared.image(pageURL: pageURL, directURL: nil) else { return nil }
        let found = dominant(in: image)
        cache.setObject(found ?? .clear, forKey: pageURL as NSString)
        return found.map { Color(uiColor: $0) }
    }

    /// Averages the icon's vivid pixels, weighted by how vivid they are, on
    /// a 12×12 copy. Nil when too little of it has colour.
    static func dominant(in image: UIImage) -> UIColor? {
        guard let cg = image.cgImage else { return nil }
        let side = 12
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side,
                bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var red = 0.0, green = 0.0, blue = 0.0, weight = 0.0, opaque = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[index + 3]) / 255
            guard alpha > 0.5 else { continue }
            opaque += 1
            let r = Double(pixels[index]) / 255 / alpha
            let g = Double(pixels[index + 1]) / 255 / alpha
            let b = Double(pixels[index + 2]) / 255 / alpha
            let high = max(r, g, b), low = min(r, g, b)
            guard high > 0.15 else { continue }
            let saturation = (high - low) / high
            guard saturation > 0.25 else { continue }
            let w = saturation * high
            red += r * w; green += g * w; blue += b * w; weight += w
        }
        // At least a few vivid pixels, or the icon reads as grey.
        guard opaque > 0, weight > opaque * 0.08 else { return nil }
        return UIColor(red: min(1, red / weight), green: min(1, green / weight), blue: min(1, blue / weight), alpha: 1)
    }
}
