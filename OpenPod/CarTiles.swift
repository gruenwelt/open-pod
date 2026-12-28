import UIKit

@MainActor enum CoverPlaceholder {
    private static let cache = NSCache<NSString, UIImage>()

    static func album(size: CGFloat = 240) -> UIImage {
        image(symbol: "square.stack.fill", seed: "album", size: size)
    }

    static func song(size: CGFloat = 160) -> UIImage {
        image(symbol: "music.note", seed: "song", size: size)
    }

    static func image(symbol: String, seed: String, size: CGFloat = 240) -> UIImage {
        let key = "\(symbol)|\(seed)|\(Int(size))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        let renderer = UIGraphicsImageRenderer(bounds: bounds, format: format)
        let image = renderer.image { context in
            let path = UIBezierPath(roundedRect: bounds, cornerRadius: size * 0.14)
            path.addClip()
            let top = UIColor(red: 0.26, green: 0.29, blue: 0.36, alpha: 1)
            let bottom = UIColor(red: 0.13, green: 0.15, blue: 0.20, alpha: 1)
            let colors = [top.cgColor, bottom.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient,
                                                     start: CGPoint(x: 0, y: 0),
                                                     end: CGPoint(x: size, y: size),
                                                     options: [])
            }
            let config = UIImage.SymbolConfiguration(pointSize: size * 0.36, weight: .medium)
            if let symbolImage = UIImage(systemName: symbol, withConfiguration: config)?
                .withTintColor(UIColor.white.withAlphaComponent(0.72), renderingMode: .alwaysOriginal) {
                let origin = CGPoint(x: (size - symbolImage.size.width) / 2, y: (size - symbolImage.size.height) / 2)
                symbolImage.draw(at: origin)
            }
        }
        cache.setObject(image, forKey: key)
        return image
    }
}

extension UIImage {
    /// CarPlay list rows only need a small leading thumbnail; resizing once here
    /// keeps scrolling smooth.
    func carThumbnail(_ side: CGFloat = 120) -> UIImage {
        preparingThumbnail(of: CGSize(width: side, height: side)) ?? self
    }
}
