@_spi(Textual) import SwiftUIMath
import AppKit
import SwiftUI

@MainActor
final class MathImageRenderer {
    static let shared = MathImageRenderer()

    private let cache = NSCache<NSString, NSImage>()
    private let descentCache = NSCache<NSString, NSNumber>()

    private init() {
        cache.countLimit = 300
        cache.totalCostLimit = 64 * 1024 * 1024

        // Descent values are tiny; a generous count keeps the lookup bounded.
        descentCache.countLimit = 300
    }

    func image(
        latex: String,
        fontSize: CGFloat,
        color: NSColor,
        displayStyle: Bool = false
    ) -> NSImage? {
        guard !latex.isEmpty else { return nil }

        let appearance = NSApp.effectiveAppearance

        // Resolving the drawing appearance and converting the color to a device
        // color space is comparatively expensive, so the cache key only uses the
        // cheap inputs and the conversion happens on a miss.
        let key = "\(latex)|\(fontSize)|\(displayStyle)|\(appearance.name.rawValue)|\(color.description)" as NSString

        if let cached = cache.object(forKey: key) {
            return cached
        }

        var rgb = color
        appearance.performAsCurrentDrawingAppearance {
            rgb = color.usingColorSpace(.deviceRGB) ?? color
        }

        let swiftUIColor = Color(
            .sRGB,
            red: rgb.redComponent,
            green: rgb.greenComponent,
            blue: rgb.blueComponent,
            opacity: rgb.alphaComponent
        )

        let content = Math(latex)
            .mathFont(.init(name: .latinModern, size: fontSize))
            .mathTypesettingStyle(displayStyle ? .display : .text)
            .foregroundStyle(swiftUIColor)
            // Math can draw outside its reported layout bounds. Force the ideal
            // size before rasterizing so accents and wide expressions are not
            // cropped by ImageRenderer.
            .fixedSize()
            .padding(.horizontal, 1)

        let renderer = ImageRenderer(content: content)
        renderer.scale = 2

        guard let image = renderer.nsImage else { return nil }
        let representation = image.representations.first
        let pixelWidth = representation?.pixelsWide ?? Int(image.size.width * 2)
        let pixelHeight = representation?.pixelsHigh ?? Int(image.size.height * 2)
        cache.setObject(image, forKey: key, cost: pixelWidth * pixelHeight * 4)
        return image
    }

    /// Distance from the math baseline to the bottom of the rendered image.
    /// Used to align inline math with the surrounding text baseline.
    func descent(
        latex: String,
        fontSize: CGFloat,
        displayStyle: Bool = false
    ) -> CGFloat {
        let key = "\(latex)|\(fontSize)|\(displayStyle)" as NSString
        if let cached = descentCache.object(forKey: key) {
            return CGFloat(cached.doubleValue)
        }

        let value = Math.typographicBounds(
            for: latex,
            fitting: ProposedViewSize(width: nil, height: nil),
            font: .init(name: .latinModern, size: fontSize),
            style: displayStyle ? .display : .text
        ).descent
        descentCache.setObject(NSNumber(value: Double(value)), forKey: key)
        return value
    }
}
