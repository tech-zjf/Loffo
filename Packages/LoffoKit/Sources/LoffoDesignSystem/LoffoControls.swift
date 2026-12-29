import SwiftUI

/// Cohesive custom button replacing native beveled AppKit bordered buttons across settings,
/// modals, and recovery surfaces so every interactive control matches Loffo's flat hairline system.
public struct LoffoActionButton: View {
    public enum Tone {
        case primary
        case secondary
        case ghost
    }

    private let title: String
    private let icon: String?
    private let tone: Tone
    private let compact: Bool
    private let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    public init(
        _ title: String,
        icon: String? = nil,
        tone: Tone = .secondary,
        compact: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.tone = tone
        self.compact = compact
        self.action = action
    }

    private var horizontalPadding: CGFloat {
        if title.isEmpty { return 6 }
        return compact ? 9 : 12
    }

    private var labelFont: Font {
        let size: CGFloat = compact ? 11.5 : 12
        let weight: Font.Weight = tone == .primary ? .semibold : .medium
        return .system(size: size, weight: weight)
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: compact ? 10.5 : 11.5, weight: .medium))
                }
                if !title.isEmpty {
                    Text(verbatim: title)
                        .font(labelFont)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .frame(height: compact ? 24 : 28)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                if tone == .secondary {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            LoffoPalette.border.opacity(isHovered && isEnabled ? 1.0 : 0.8),
                            lineWidth: 0.75)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1.0 : 0.45)
        .onHover { isHovered = $0 }
        .loffoCursor(.pointingHand)
    }

    private var foregroundColor: Color {
        switch tone {
        case .primary: .white
        case .secondary: LoffoPalette.text
        case .ghost: isHovered ? LoffoPalette.text : LoffoPalette.secondary
        }
    }

    private var backgroundColor: Color {
        switch tone {
        case .primary:
            isHovered && isEnabled ? LoffoPalette.accent.opacity(0.9) : LoffoPalette.accent
        case .secondary:
            isHovered && isEnabled ? LoffoPalette.sidebarKeyboardFocus : LoffoPalette.sidebarSurface
        case .ghost:
            isHovered && isEnabled ? LoffoPalette.sidebarKeyboardFocus : .clear
        }
    }
}

/// Custom flat segmented control aligned with Loffo's surface tokens.
public struct LoffoSegmentedControl<Selection: Hashable>: View {
    public struct Option: Identifiable {
        public let value: Selection
        public let title: String
        public let icon: String?
        public var id: Selection { value }

        public init(_ value: Selection, title: String, icon: String? = nil) {
            self.value = value
            self.title = title
            self.icon = icon
        }
    }

    @Binding private var selection: Selection
    private let options: [Option]

    public init(selection: Binding<Selection>, options: [Option]) {
        self._selection = selection
        self.options = options
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = selection == option.value
                Button {
                    selection = option.value
                } label: {
                    HStack(spacing: 4) {
                        if let icon = option.icon {
                            Image(systemName: icon)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                        }
                        Text(verbatim: option.title)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? LoffoPalette.text : LoffoPalette.secondary)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .frame(maxWidth: .infinity)
                    .background(
                        isSelected ? LoffoPalette.elevatedSurface : .clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(LoffoPalette.border.opacity(0.85), lineWidth: 0.6)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .loffoCursor(.pointingHand)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(LoffoPalette.sidebarSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(LoffoPalette.border.opacity(0.7), lineWidth: 0.65)
        }
    }
}

/// Understated flat switch matching Loffo's neutral chrome and accent tint.
public struct LoffoToggleSwitch: View {
    @Binding private var isOn: Bool
    private let label: String

    public init(_ label: String = "", isOn: Binding<Bool>) {
        self.label = label
        self._isOn = isOn
    }

    public var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? LoffoPalette.accent : LoffoPalette.border.opacity(0.95))
                    .frame(width: 34, height: 19)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.16), radius: 1.5, y: 0.5)
                    .frame(width: 15, height: 15)
                    .padding(2)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: isOn ? "On" : "Off"))
        .accessibilityAddTraits(.isToggle)
    }
}

/// Unified toolbar and panel icon button enforcing one consistent stroke weight, hit target,
/// corner radius, and hover surface across headers, sidebars, and tabs.
public struct LoffoIconButton: View {
    private let systemImage: String
    private let label: String
    private let isActive: Bool
    private let activeTint: Color
    private let size: CGFloat
    private let iconSize: CGFloat
    private let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    public init(
        systemImage: String,
        label: String,
        isActive: Bool = false,
        activeTint: Color = LoffoPalette.accent,
        size: CGFloat = 26,
        iconSize: CGFloat = 12.5,
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.label = label
        self.isActive = isActive
        self.activeTint = activeTint
        self.size = size
        self.iconSize = iconSize
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(foregroundColor)
                .frame(width: size, height: size)
                .background(backgroundColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1.0 : 0.42)
        .onHover { isHovered = $0 }
        .loffoCursor(.pointingHand)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
        .help(label)
    }

    private var foregroundColor: Color {
        if isActive { return activeTint }
        if isHovered && isEnabled { return LoffoPalette.text }
        return LoffoPalette.secondary
    }

    private var backgroundColor: Color {
        if isActive { return LoffoPalette.accentSubtle }
        if isHovered && isEnabled { return LoffoPalette.hoverSurface }
        return .clear
    }
}

/// Cohesive 26 pt pill/rounded toolbar control unifying text+icon actions across the top bar
/// and sidebar footers (`History`, `Outline`, `Reviewed`, `Branch`, `Copy for AI`).
public struct LoffoPillButton: View {
    public enum Style {
        case subtle
        case bordered
        case accent
        case positive
    }

    private let title: String
    private let icon: String?
    private let badge: String?
    private let style: Style
    private let height: CGFloat
    private let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    public init(
        _ title: String,
        icon: String? = nil,
        badge: String? = nil,
        style: Style = .subtle,
        height: CGFloat = 26,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.badge = badge
        self.style = style
        self.height = height
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(iconColor)
                }
                if !title.isEmpty {
                    Text(verbatim: title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(textColor)
                        .lineLimit(1)
                }
                if let badge, !badge.isEmpty {
                    Text(verbatim: badge)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(badgeForeground)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(badgeBackground, in: Capsule())
                }
            }
            .padding(.horizontal, 8)
            .frame(height: height)
            .fixedSize(horizontal: true, vertical: false)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                if showsBorder {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 0.75)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1.0 : 0.45)
        .onHover { isHovered = $0 }
        .loffoCursor(.pointingHand)
    }

    private var showsBorder: Bool {
        switch style {
        case .bordered, .positive: true
        case .subtle, .accent: false
        }
    }

    private var iconColor: Color {
        switch style {
        case .subtle, .bordered:
            isHovered && isEnabled ? LoffoPalette.text : LoffoPalette.secondary
        case .accent:
            LoffoPalette.accent
        case .positive:
            LoffoPalette.added
        }
    }

    private var textColor: Color {
        switch style {
        case .subtle, .bordered: LoffoPalette.text
        case .accent: LoffoPalette.accent
        case .positive: LoffoPalette.added
        }
    }

    private var badgeForeground: Color {
        switch style {
        case .accent: LoffoPalette.accent
        case .positive: LoffoPalette.added
        case .subtle, .bordered: LoffoPalette.secondary
        }
    }

    private var badgeBackground: Color {
        switch style {
        case .accent: LoffoPalette.accent.opacity(0.14)
        case .positive: LoffoPalette.added.opacity(0.14)
        case .subtle, .bordered: LoffoPalette.toolbarControlFill
        }
    }

    private var backgroundColor: Color {
        switch style {
        case .subtle:
            isHovered && isEnabled ? LoffoPalette.hoverSurface : .clear
        case .bordered:
            isHovered && isEnabled ? LoffoPalette.hoverSurface : LoffoPalette.toolbarControlFill
        case .accent:
            isHovered && isEnabled ? LoffoPalette.accent.opacity(0.16) : LoffoPalette.accentSubtle
        case .positive:
            isHovered && isEnabled ? LoffoPalette.added.opacity(0.18) : LoffoPalette.addedSubtle
        }
    }

    private var borderColor: Color {
        switch style {
        case .positive: LoffoPalette.added.opacity(0.32)
        default: LoffoPalette.border.opacity(isHovered && isEnabled ? 1.0 : 0.8)
        }
    }
}

/// Flat rounded-square checkbox replacing AppKit's native checkbox style in Git Graph.
public struct LoffoCheckbox: View {
    @Binding private var isOn: Bool
    private let title: String?
    private let iconOnly: String?
    private let accessibilityLabelText: String

    @State private var isHovered = false

    public init(
        _ title: String? = nil,
        iconOnly: String? = nil,
        accessibilityLabel: String,
        isOn: Binding<Bool>
    ) {
        self.title = title
        self.iconOnly = iconOnly
        self.accessibilityLabelText = accessibilityLabel
        self._isOn = isOn
    }

    public var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isOn ? LoffoPalette.accent : LoffoPalette.sidebarSurface)
                        .frame(width: 14, height: 14)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(
                            isOn
                                ? LoffoPalette.accent
                                : LoffoPalette.border.opacity(isHovered ? 1.0 : 0.9),
                            lineWidth: 1
                        )
                        .frame(width: 14, height: 14)
                    if isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Color.white)
                    }
                }
                if let iconOnly {
                    Image(systemName: iconOnly)
                        .font(.system(size: 11.5))
                        .foregroundStyle(LoffoPalette.secondary)
                } else if let title {
                    Text(verbatim: title)
                        .font(.system(size: 11.5))
                        .foregroundStyle(LoffoPalette.text)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 4)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .loffoCursor(.pointingHand)
        .accessibilityLabel(Text(verbatim: accessibilityLabelText))
        .accessibilityValue(Text(verbatim: isOn ? "On" : "Off"))
        .accessibilityAddTraits(.isToggle)
        .help(accessibilityLabelText)
    }
}
