import AppKit
import Foundation
import LoffoDesignSystem
import LoffoDomain
import SwiftUI

/// Semantic editor colors. VS Code TextMate theme scopes and Zed syntax maps resolve for both
/// light and dark reading surfaces while preserving WCAG 4.5 contrast.
public struct EditorSyntaxTheme: Sendable, Equatable {
    public static let maximumImportBytes = 2 * 1_024 * 1_024
    private var colors: [SyntaxKind: String]
    private var foregroundHex: String
    private var darkColors: [SyntaxKind: String]
    private var darkForegroundHex: String

    private static let standardLightColors: [SyntaxKind: String] = [
        .keyword: "AD1AF2", .string: "337B5C", .comment: "0D6E21", .number: "E07A20",
        .type: "000950", .importPath: "D61F27", .functionCall: "850023", .constructor: "006270",
        .parameter: "4470F6", .property: "6F42C1", .constant: "B85C00",
        .heading: "34304A", .markup: "8B6B40", .link: "176B87", .code: "4D5967",
    ]

    private static let standardDarkColors: [SyntaxKind: String] = [
        .keyword: "D38CFF", .string: "7FD4A8", .comment: "7B8794", .number: "F4A261",
        .type: "8ECAE6", .importPath: "FF8585", .functionCall: "F59E9E", .constructor: "70D6D6",
        .parameter: "8EB2FF", .property: "C3A6FF", .constant: "F2B872",
        .heading: "E2DCFF", .markup: "D9B98B", .link: "72C8E8", .code: "A6B5C6",
    ]

    public static let standard = EditorSyntaxTheme(
        lightColors: standardLightColors, lightForeground: "000950",
        darkColors: standardDarkColors, darkForeground: "E6EAF2")

    public init(colors: [SyntaxKind: String], foreground: String = "000950") {
        self.init(
            lightColors: colors, lightForeground: foreground,
            darkColors: colors, darkForeground: foreground)
    }

    private init(
        lightColors: [SyntaxKind: String], lightForeground: String,
        darkColors: [SyntaxKind: String], darkForeground: String
    ) {
        self.colors = lightColors.mapValues { ReadingRGB.readableInk($0, for: .light) }
        self.foregroundHex = ReadingRGB.readableInk(lightForeground, for: .light)
        self.darkColors = darkColors.mapValues { ReadingRGB.readableInk($0, for: .dark) }
        self.darkForegroundHex = ReadingRGB.readableInk(darkForeground, for: .dark)
    }

    public func color(for kind: SyntaxKind) -> Color {
        Color(nsColor: nsColor(for: kind))
    }

    public func hexColor(for kind: SyntaxKind) -> String {
        colors[kind] ?? Self.standard.colors[kind] ?? "000950"
    }

    public func hexDarkColor(for kind: SyntaxKind) -> String {
        darkColors[kind] ?? Self.standard.darkColors[kind] ?? "E6EAF2"
    }

    public var hexForeground: String { foregroundHex }
    public var hexDarkForeground: String { darkForegroundHex }
    public var foreground: Color { Color(nsColor: nsForeground) }

    public var nsForeground: NSColor {
        Self.dynamicNSColor(lightHex: foregroundHex, darkHex: darkForegroundHex)
    }

    public func nsColor(for kind: SyntaxKind) -> NSColor {
        Self.dynamicNSColor(lightHex: hexColor(for: kind), darkHex: hexDarkColor(for: kind))
    }

    private static func dynamicNSColor(lightHex: String, darkHex: String) -> NSColor {
        let light = nsColor(hex: lightHex, fallback: 0x10111A)
        let dark = nsColor(hex: darkHex, fallback: 0xE6EAF2)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    private static func nsColor(hex: String, fallback: UInt64) -> NSColor {
        var value = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if value.count == 8 { value = String(value.prefix(6)) }
        let number = UInt64(value, radix: 16) ?? fallback
        return NSColor(
            srgbRed: CGFloat((number >> 16) & 0xFF) / 255,
            green: CGFloat((number >> 8) & 0xFF) / 255,
            blue: CGFloat(number & 0xFF) / 255,
            alpha: 1)
    }

    /// Imports syntax colors from VS Code/TextMate or Zed theme JSON without changing Loffo's chrome.
    public init(importing data: Data) throws {
        guard data.count <= Self.maximumImportBytes,
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw ThemeImportError.invalidTheme }

        if let tokenColors = root["tokenColors"] as? [[String: Any]] {
            let colors = root["colors"] as? [String: Any]
            let settings = root["settings"] as? [String: Any]
            self = try Self.importingVSCode(
                tokenColors: tokenColors,
                foreground: colors?["editor.foreground"] as? String ?? settings?["foreground"] as? String)
            return
        }

        let themeObject: [String: Any]
        if let themes = root["themes"] as? [[String: Any]], let first = themes.first {
            themeObject = first
        } else {
            themeObject = root
        }
        guard let style = themeObject["style"] as? [String: Any],
            let syntax = style["syntax"] as? [String: Any]
        else { throw ThemeImportError.invalidTheme }
        var lightResult = Self.standardLightColors
        var darkResult = Self.standardDarkColors
        for (name, rawStyle) in syntax {
            let value = rawStyle as? [String: Any]
            let color = value?["color"] as? String ?? rawStyle as? String
            guard let color, Self.isHexColor(color) else { continue }
            Self.apply(color: color, scope: name.lowercased(), to: &lightResult)
            Self.apply(color: color, scope: name.lowercased(), to: &darkResult)
        }
        guard !syntax.isEmpty else { throw ThemeImportError.invalidTheme }
        let lightForeground: String
        let darkForeground: String
        if let value = style["foreground"] as? String, Self.isHexColor(value) {
            lightForeground = value
            darkForeground = value
        } else {
            lightForeground = Self.standard.hexForeground
            darkForeground = Self.standard.hexDarkForeground
        }
        self.init(
            lightColors: lightResult, lightForeground: lightForeground,
            darkColors: darkResult, darkForeground: darkForeground)
    }

    private static func importingVSCode(
        tokenColors: [[String: Any]], foreground: String?
    ) throws -> EditorSyntaxTheme {
        var lightResult = Self.standardLightColors
        var darkResult = Self.standardDarkColors
        let lightForeground: String
        let darkForeground: String
        if let value = foreground, Self.isHexColor(value) {
            lightForeground = value
            darkForeground = value
        } else {
            lightForeground = Self.standard.hexForeground
            darkForeground = Self.standard.hexDarkForeground
        }
        for rule in tokenColors {
            guard let settings = rule["settings"] as? [String: Any],
                let foreground = settings["foreground"] as? String,
                Self.isHexColor(foreground)
            else { continue }
            let scopes: [String]
            if let values = rule["scope"] as? [String] {
                scopes = values
            } else if let value = rule["scope"] as? String {
                scopes = value.split(separator: ",").map(String.init)
            } else {
                continue
            }
            for scope in scopes.map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) {
                Self.apply(color: foreground, scope: scope, to: &lightResult)
                Self.apply(color: foreground, scope: scope, to: &darkResult)
            }
        }
        guard !tokenColors.isEmpty else { throw ThemeImportError.invalidTheme }
        return EditorSyntaxTheme(
            lightColors: lightResult, lightForeground: lightForeground,
            darkColors: darkResult, darkForeground: darkForeground)
    }

    private static func apply(color: String, scope: String, to colors: inout [SyntaxKind: String]) {
        switch scope {
        case "property":
            colors[.property] = color
            return
        case "constant":
            colors[.constant] = color
            return
        case "heading":
            colors[.heading] = color
            return
        case "markup":
            colors[.markup] = color
            return
        case "link":
            colors[.link] = color
            return
        case "code":
            colors[.code] = color
            return
        case "function":
            colors[.functionCall] = color
            return
        case "type":
            colors[.type] = color
            return
        case "parameter":
            colors[.parameter] = color
            return
        case "number":
            colors[.number] = color
            return
        case "string":
            colors[.string] = color
            return
        case "keyword":
            colors[.keyword] = color
            return
        case "comment":
            colors[.comment] = color
            return
        default: break
        }
        if scope.contains("comment") { colors[.comment] = color }
        if scope.contains("string") { colors[.string] = color }
        if scope.contains("keyword") || scope.contains("storage") { colors[.keyword] = color }
        if scope.contains("numeric") || scope.contains("number") { colors[.number] = color }
        if scope.contains("entity.name.type") || scope.contains("support.type") {
            colors[.type] = color
            colors[.constructor] = color
        }
        if scope.contains("entity.name.function") || scope.contains("support.function") {
            colors[.functionCall] = color
        }
        if scope.contains("variable.parameter") { colors[.parameter] = color }
        if scope.contains("property") || scope.split(separator: ".").contains("key") {
            colors[.property] = color
        }
        if scope.contains("constant") || scope.contains("boolean") { colors[.constant] = color }
        if scope.contains("heading") || scope.contains("text.title") { colors[.heading] = color }
        if scope.contains("punctuation") || scope.contains("markup") { colors[.markup] = color }
        if scope.contains("link") || scope.contains("uri") || scope.contains("reference") {
            colors[.link] = color
        }
        if scope.contains("code") || scope.contains("literal") { colors[.code] = color }
    }

    private static func isHexColor(_ value: String) -> Bool {
        let digits = value.hasPrefix("#") ? value.dropFirst() : Substring(value)
        return (digits.count == 6 || digits.count == 8) && digits.allSatisfy(\.isHexDigit)
    }
}

public enum ThemeImportError: Error {
    case invalidTheme
}
