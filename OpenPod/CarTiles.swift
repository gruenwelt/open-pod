import UIKit

/// Locally rendered radio monograms and neutral cover placeholders. Radio
/// stations never use a song's cover art, so no stale artwork can leak into
/// CarPlay lists, Now Playing or the lock screen.
@MainActor enum StationTile {
    private static let cache = NSCache<NSString, UIImage>()

    private static let palettes: [(UIColor, UIColor)] = [
        (UIColor(red: 0.98, green: 0.45, blue: 0.27, alpha: 1), UIColor(red: 0.85, green: 0.20, blue: 0.16, alpha: 1)),
        (UIColor(red: 0.33, green: 0.62, blue: 1.00, alpha: 1), UIColor(red: 0.12, green: 0.31, blue: 0.82, alpha: 1)),
        (UIColor(red: 0.24, green: 0.78, blue: 0.52, alpha: 1), UIColor(red: 0.06, green: 0.48, blue: 0.30, alpha: 1)),
        (UIColor(red: 0.69, green: 0.43, blue: 0.98, alpha: 1), UIColor(red: 0.39, green: 0.18, blue: 0.74, alpha: 1)),
        (UIColor(red: 0.99, green: 0.62, blue: 0.24, alpha: 1), UIColor(red: 0.88, green: 0.36, blue: 0.10, alpha: 1)),
        (UIColor(red: 0.96, green: 0.34, blue: 0.55, alpha: 1), UIColor(red: 0.76, green: 0.12, blue: 0.33, alpha: 1)),
        (UIColor(red: 0.20, green: 0.72, blue: 0.78, alpha: 1), UIColor(red: 0.06, green: 0.42, blue: 0.52, alpha: 1)),
        (UIColor(red: 0.48, green: 0.52, blue: 0.86, alpha: 1), UIColor(red: 0.25, green: 0.27, blue: 0.62, alpha: 1))
    ]

    private static func hash(_ seed: String) -> UInt64 {
        var value: UInt64 = 14695981039346656037
        for byte in seed.utf8 {
            value ^= UInt64(byte)
            value = value &* 1099511628211
        }
        return value
    }

    static func image(for station: Reply.Radio, size: CGFloat = 300) -> UIImage {
        image(title: station.displayName, seed: station.id, size: size)
    }

    static func image(title: String, seed: String, size: CGFloat = 300) -> UIImage {
        let name = StationName(title).title
        let text = name.isEmpty ? "R" : name
        let key = "\(text)|\(seed)|\(Int(size))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let (start, end) = palettes[Int(hash(seed) % UInt64(palettes.count))]
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        let renderer = UIGraphicsImageRenderer(bounds: bounds, format: format)
        let image = renderer.image { context in
            let path = UIBezierPath(roundedRect: bounds, cornerRadius: size * 0.14)
            path.addClip()
            // Diagonal gradient.
            let colors = [start.cgColor, end.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient,
                                                     start: CGPoint(x: 0, y: 0),
                                                     end: CGPoint(x: size, y: size),
                                                     options: [])
            }
            // Concentric arcs radiating from the top-right corner.
            let corner = CGPoint(x: size, y: 0)
            let radiusStep = size * 0.21
            let lineWidth = size * 0.065
            for index in 1...6 {
                let radius = radiusStep * CGFloat(index)
                let arc = UIBezierPath()
                arc.addArc(withCenter: corner, radius: radius, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
                arc.lineWidth = lineWidth
                arc.lineCapStyle = .round
                UIColor.white.withAlphaComponent(0.22).setStroke()
                arc.stroke()
            }
            // Full radio name, bottom-left, white and bold.
            let padding = size * 0.085
            let textWidth = size - padding * 2
            let boxHeight = size * 0.38
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            let nsText = NSString(string: text)
            // Measure with an unlimited-height line box: a tight height makes
            // boundingRect report the clipped, understated height.
            func textHeight(_ fontSize: CGFloat) -> CGFloat {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: fontSize, weight: .bold),
                    .foregroundColor: UIColor.white,
                    .paragraphStyle: paragraph
                ]
                return nsText.boundingRect(with: CGSize(width: textWidth, height: 10000),
                                          options: [.usesLineFragmentOrigin, .usesFontLeading],
                                          attributes: attrs, context: nil).height
            }
            var fontSize: CGFloat = size * 0.15
            let minFontSize = size * 0.055
            while fontSize > minFontSize, textHeight(fontSize) > boxHeight { fontSize *= 0.92 }
            let attributes2: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: fontSize, weight: .bold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: paragraph
            ]
            let needed = nsText.boundingRect(with: CGSize(width: textWidth, height: 10000),
                                            options: [.usesLineFragmentOrigin, .usesFontLeading],
                                            attributes: attributes2, context: nil)
            // Keep the last line off the bottom edge; align to the bottom of the tile.
            let drawBox = CGRect(x: padding,
                                 y: size - padding - needed.height,
                                 width: textWidth,
                                 height: needed.height)
            nsText.draw(in: drawBox, withAttributes: attributes2)
        }
        cache.setObject(image, forKey: key)
        return image
    }
}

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
