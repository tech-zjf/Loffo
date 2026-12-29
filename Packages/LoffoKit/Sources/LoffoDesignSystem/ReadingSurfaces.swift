import AppKit
import Foundation
import SwiftUI

package enum ReadingAppearance: Sendable, Equatable {
    case light
    case dark
}

/// Colors for source and diff resolve against light and dark reading canvases with WCAG 4.5 ink contrast.
package struct ReadingRGB: Sendable {
    let red: Double
    let green: Double
    let blue: Double

    init(_ red: Double, _ green: Double, _ blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    private static let lightSurfaces = [
        ReadingRGB(1, 1, 1), selection, added, removed,
    ]
    private static let darkSurfaces = [
        darkSurface, darkSelection, darkAdded, darkRemoved,
    ]

    static let selection = ReadingRGB(0.993, 0.940, 0.920)
    static let added = ReadingRGB(0.945, 0.975, 0.947)
    static let removed = ReadingRGB(0.994, 0.943, 0.950)
    static let addedWord = ReadingRGB(0.796, 0.937, 0.820)
    static let removedWord = ReadingRGB(0.976, 0.804, 0.827)

    static let darkSurface = ReadingRGB(0.082, 0.086, 0.102)
    static let darkSelection = ReadingRGB(0.180, 0.133, 0.114)
    static let darkAdded = ReadingRGB(0.086, 0.169, 0.118)
    static let darkRemoved = ReadingRGB(0.192, 0.094, 0.110)
    static let darkAddedWord = ReadingRGB(0.145, 0.325, 0.208)
    static let darkRemovedWord = ReadingRGB(0.392, 0.153, 0.184)

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

    static func dynamic(light: ReadingRGB, dark: ReadingRGB) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark.nsColor : light.nsColor
            })
    }

    private var luminance: Double {
        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    // Use the darker adjacent 8-bit representation so quantizing the light canvas cannot drop below 4.5.
    private static let maxLightInkLuminance =
        ((lightSurfaces.map {
            ReadingRGB(floor($0.red * 255) / 255, floor($0.green * 255) / 255, floor($0.blue * 255) / 255)
                .luminance
        }.min() ?? 0) + 0.05) / 4.5 - 0.05

    // Use the lighter adjacent 8-bit representation so quantizing the dark canvas cannot drop below 4.5.
    private static let minDarkInkLuminance =
        ((darkSurfaces.map {
            ReadingRGB(ceil($0.red * 255) / 255, ceil($0.green * 255) / 255, ceil($0.blue * 255) / 255)
                .luminance
        }.max() ?? 0) + 0.05) * 4.5 - 0.05

    package static func readableInk(_ hex: String, for appearance: ReadingAppearance = .light) -> String {
        let digits = hex.hasPrefix("#") ? hex.dropFirst() : Substring(hex)
        guard digits.count == 6 || digits.count == 8, let rgb = UInt32(digits.prefix(6), radix: 16) else {
            return appearance == .dark ? "E6EAF2" : "000950"
        }
        let r = Double((rgb >> 16) & 255)
        let g = Double((rgb >> 8) & 255)
        let b = Double(rgb & 255)
        switch appearance {
        case .light:
            guard ReadingRGB(r / 255, g / 255, b / 255).luminance > maxLightInkLuminance else { return hex }
            var low = 0
            var high = 255
            // Find the lightest hue-preserving 8-bit shade passing every light reading background.
            while low < high {
                let mid = (low + high + 1) / 2
                let scale = Double(mid) / (255 * 255)
                if ReadingRGB(r * scale, g * scale, b * scale).luminance <= maxLightInkLuminance {
                    low = mid
                } else {
                    high = mid - 1
                }
            }
            let scale = Double(low) / 255
            return String(format: "#%02X%02X%02X", Int(r * scale), Int(g * scale), Int(b * scale))
        case .dark:
            guard ReadingRGB(r / 255, g / 255, b / 255).luminance < minDarkInkLuminance else { return hex }
            var low = 0
            var high = 255
            // Blend toward white just enough to satisfy WCAG 4.5 on every dark reading background.
            while low < high {
                let mid = (low + high) / 2
                let t = Double(mid) / 255.0
                let nr = (r + (255 - r) * t) / 255.0
                let ng = (g + (255 - g) * t) / 255.0
                let nb = (b + (255 - b) * t) / 255.0
                if ReadingRGB(nr, ng, nb).luminance >= minDarkInkLuminance {
                    high = mid
                } else {
                    low = mid + 1
                }
            }
            let t = Double(low) / 255.0
            let nr = Int(ceil(r + (255 - r) * t))
            let ng = Int(ceil(g + (255 - g) * t))
            let nb = Int(ceil(b + (255 - b) * t))
            return String(format: "#%02X%02X%02X", min(255, nr), min(255, ng), min(255, nb))
        }
    }
}
