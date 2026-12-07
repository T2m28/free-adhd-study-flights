import SwiftUI
import ImageIO

struct CabinWindowLayout {
    let photoRect: CGRect
    let side: WindowSeatSide
    let topInset: CGFloat
    let leadingInset: CGFloat
    let bottomInset: CGFloat

    init(size: CGSize, side: WindowSeatSide, pan: Double) {
        self.side = side
        // Frame the glass closely while keeping its original photographic proportions.
        let scale = max(0, min(size.height / 980, size.width / 1000))
        let glassCenterX: CGFloat = side == .left ? 794 : 1536 - 794
        let turn = CGFloat(min(1, max(-1, pan / WindowSeatSide.panLimit)))
        let lean = -turn * min(26, size.width * 0.025)
        let rect = CGRect(x: size.width / 2 - glassCenterX * scale + lean,
                          y: (size.height - 1024 * scale) / 2,
                          width: 1536 * scale, height: 1024 * scale)
        photoRect = rect
        // The first transparent row is 69. Keep the imagery above that inner edge.
        topInset = max(0, rect.minY + 62 * scale)
        // At row 850 the clear opening spans columns 426...1165. Leave room for
        // Apple's native logo and legal link above both the sill and the flight HUD.
        let creditX: CGFloat = side == .left ? 445 : 1536 - 1145
        leadingInset = max(0, rect.minX + creditX * scale)
        bottomInset = max(62, size.height - (rect.minY + 850 * scale))
    }
}

struct CabinWindowView: View {
    let layout: CabinWindowLayout

    // The complete photograph draws in one pass at ordinary window sizes. Very wide
    // or tall windows extend only the outside wall, never the seal or opening.
    private static let photo: [[Image]]? = {
        guard let url = Bundle.main.url(forResource: "CabinWindowFrame", withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        func spans(_ length: Int) -> [(Int, Int)] { [(0, 2), (0, length), (length - 2, 2)] }
        return spans(image.height).map { y, h in
            spans(image.width).map { x, w in
                let slice = image.cropping(to: CGRect(x: x, y: y, width: w, height: h)) ?? image
                return Image(decorative: slice, scale: 1, orientation: .up)
            }
        }
    }()

    var body: some View {
        Canvas { context, size in
            guard let photo = Self.photo else { return }
            var ctx = context
            var rect = layout.photoRect
            if layout.side == .right {
                ctx.translateBy(x: size.width, y: 0)
                ctx.scaleBy(x: -1, y: 1)
                rect.origin.x = size.width - rect.maxX
            }
            // Tuck the extensions under the photograph to keep fractional edges opaque
            // during a pan, including on displays with different backing scales.
            func spans(_ start: CGFloat, _ length: CGFloat, _ limit: CGFloat) -> [(CGFloat, CGFloat)] {
                let end = start + length
                return [(0, start > 0 ? start + 2 : 0), (start, length),
                        (end - 2, end < limit ? limit - end + 2 : 0)]
            }
            let xs = spans(rect.minX, rect.width, size.width)
            let ys = spans(rect.minY, rect.height, size.height)
            for (row, (y, h)) in ys.enumerated() where h > 0 {
                for (col, (x, w)) in xs.enumerated() where w > 0 && (row != 1 || col != 1) {
                    ctx.draw(photo[row][col], in: CGRect(x: x, y: y, width: w, height: h))
                }
            }
            ctx.draw(photo[1][1], in: rect)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
