import Foundation
import SwiftUI

/// Colors for source and diff share a light canvas. Ink is resolved once when a theme is loaded.
package struct ReadingRGB: Sendable {
    let red: Double
    let green: Double
    let blue: Double

    init(_ red: Double, _ green: Double, _ blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    private static let surfaces = [
        ReadingRGB(1, 1, 1), selection, added, removed,
    ]
    static let selection = ReadingRGB(0.993, 0.940, 0.920)
    static let added = ReadingRGB(0.945, 0.975, 0.947)
    static let removed = ReadingRGB(0.994, 0.943, 0.950)
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }

    private var luminance: Double {
        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    // Use the darker adjacent 8-bit representation so quantizing the canvas cannot drop below 4.5.
    private static let maxInkLuminance =
        ((surfaces.map {
            ReadingRGB(floor($0.red * 255) / 255, floor($0.green * 255) / 255, floor($0.blue * 255) / 255)
                .luminance
        }.min() ?? 0) + 0.05) / 4.5 - 0.05

    package static func readableInk(_ hex: String) -> String {
        let digits = hex.hasPrefix("#") ? hex.dropFirst() : Substring(hex)
        guard digits.count == 6 || digits.count == 8, let rgb = UInt32(digits.prefix(6), radix: 16) else {
            return "000950"
        }
        let r = Double((rgb >> 16) & 255)
        let g = Double((rgb >> 8) & 255)
        let b = Double(rgb & 255)
        guard ReadingRGB(r / 255, g / 255, b / 255).luminance > maxInkLuminance else { return hex }
        var low = 0
        var high = 255
        // Find the lightest hue-preserving 8-bit shade passing every reading background.
        while low < high {
            let mid = (low + high + 1) / 2
            let scale = Double(mid) / (255 * 255)
            if ReadingRGB(r * scale, g * scale, b * scale).luminance <= maxInkLuminance {
                low = mid
            } else {
                high = mid - 1
            }
        }
        let scale = Double(low) / 255
        return String(format: "#%02X%02X%02X", Int(r * scale), Int(g * scale), Int(b * scale))
    }
}
