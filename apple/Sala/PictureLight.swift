import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The light a picture gives off: six average colours for the 3D hall, and one tint for buttons and bars.
struct PictureLight {
    static let width = 48, height = 27

    /// Two rows of three, from the top left, in linear light.
    var cells: [SIMD3<Float>]
    var tint: Color
    /// The picture at 48 × 27, RGBA: the blurred reflection on the floor.
    var pixels: [UInt8]

    static let dark = PictureLight(cells: Array(repeating: SIMD3(0.02, 0.016, 0.014), count: 6), tint: Theme.warm,
                                   pixels: Array(repeating: 0, count: width * height * 4))

    init(cells: [SIMD3<Float>], tint: Color, pixels: [UInt8]) {
        self.cells = cells
        self.tint = tint
        self.pixels = pixels
    }

    init(_ image: UIImage) {
        let w = Self.width, h = Self.height
        let data = PictureBitmap.rgba(image, width: w, height: h)
        var cells: [SIMD3<Float>] = []
        for row in 0..<2 {
            for column in 0..<3 {
                var sum = SIMD3<Float>.zero
                var n: Float = 0
                for y in stride(from: row * 13, to: row * 13 + 13, by: 2) {
                    for x in stride(from: column * 16, to: column * 16 + 16, by: 2) {
                        let k = (y * w + x) * 4
                        sum.x += pow(Float(data[k]) / 255, 2.2)
                        sum.y += pow(Float(data[k + 1]) / 255, 2.2)
                        sum.z += pow(Float(data[k + 2]) / 255, 2.2)
                        n += 1
                    }
                }
                sum /= n
                // Dark films still have to light the room a little, bright ones must not burn it.
                let gain: Float = 0.62 / pow(0.06 + (sum.x + sum.y + sum.z) / 3, 0.45)
                cells.append(sum * gain)
            }
        }
        self.cells = cells
        self.pixels = data
        self.tint = Self.tint(of: data)
    }

    /// The colour that stands out most, made light enough to read on black.
    private static func tint(of data: [UInt8]) -> Color {
        var x: CGFloat = 0, y: CGFloat = 0, weight: CGFloat = 0, saturation: CGFloat = 0
        for k in stride(from: 0, to: data.count, by: 4) {
            let r = CGFloat(data[k]) / 255, g = CGFloat(data[k + 1]) / 255, b = CGFloat(data[k + 2]) / 255
            let high = max(r, g, b), low = min(r, g, b), span = high - low
            guard span > 0.06 else { continue }
            var hue: CGFloat
            if high == r { hue = (g - b) / span } else if high == g { hue = 2 + (b - r) / span } else { hue = 4 + (r - g) / span }
            hue *= .pi / 3
            let w = span * high * high   // bright and colourful counts most: the lamp, not the night around it
            x += cos(hue) * w
            y += sin(hue) * w
            saturation += span / high * w
            weight += w
        }
        guard weight > 4 else { return Theme.warm }
        var hue = atan2(y, x) / (2 * .pi)
        if hue < 0 { hue += 1 }
        return Color(hue: hue, saturation: min(0.46, max(0.22, saturation / weight * 0.6)), brightness: 1)
    }
}

enum PictureBitmap {
    /// The image drawn to fill `width` × `height`, cropping what sticks out, as RGBA bytes from the top row.
    static func rgba(_ image: UIImage, width: Int, height: Int) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let source = image.cgImage else { return data }
        data.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.interpolationQuality = .high
            let scale = max(CGFloat(width) / CGFloat(source.width), CGFloat(height) / CGFloat(source.height))
            let size = CGSize(width: CGFloat(source.width) * scale, height: CGFloat(source.height) * scale)
            context.draw(source, in: CGRect(x: (CGFloat(width) - size.width) / 2, y: (CGFloat(height) - size.height) / 2,
                                            width: size.width, height: size.height))
        }
        return data
    }
}
