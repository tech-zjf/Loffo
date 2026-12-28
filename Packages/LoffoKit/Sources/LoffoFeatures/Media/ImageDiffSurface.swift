import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct ImageDiffSurface: View {
    enum Mode: String, CaseIterable, Identifiable {
        case sideBySide
        case swipe
        case onionSkin

        var id: String { rawValue }
    }

    let comparison: ImageComparisonPreview
    let path: String?
    let store: ThumbnailDisplayStore
    var onPresented: (@MainActor () -> Void)? = nil

    @State private var mode: Mode = .sideBySide
    @State private var swipeFraction: CGFloat = 0.5
    @State private var onionOpacity: Double = 0.5
    @State private var zoomScale: CGFloat = 1.0
    @State private var beforeReadyThumbnailID: ObjectIdentifier?
    @State private var afterReadyThumbnailID: ObjectIdentifier?
    @State private var certifiedComparison: ImageComparisonPreview?

    private var canOverlay: Bool {
        comparison.before != nil && comparison.after != nil
    }

    private var effectiveMode: Mode {
        canOverlay ? mode : .sideBySide
    }

    private var allVisibleRastersReady: Bool {
        let beforeOK =
            comparison.before == nil
            || beforeReadyThumbnailID == comparison.before?.preview.thumbnail.id
        let afterOK =
            comparison.after == nil
            || afterReadyThumbnailID == comparison.after?.preview.thumbnail.id
        return beforeOK && afterOK
    }

    var body: some View {
        VStack(spacing: 0) {
            controlHeader
            LoffoPalette.border.frame(height: 0.5)
            comparisonCanvas
            LoffoPalette.border.frame(height: 0.5)
            metadataFooter
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LoffoPalette.comparisonSurface)
        .onChange(of: comparison) {
            certifiedComparison = nil
            certifyIfReady()
        }
    }

    private func certifyIfReady() {
        guard allVisibleRastersReady, certifiedComparison != comparison else { return }
        certifiedComparison = comparison
        onPresented?()
    }

    private func markBeforeReady(_ id: ObjectIdentifier) {
        if beforeReadyThumbnailID != id {
            beforeReadyThumbnailID = id
        }
        certifyIfReady()
    }

    private func markAfterReady(_ id: ObjectIdentifier) {
        if afterReadyThumbnailID != id {
            afterReadyThumbnailID = id
        }
        certifyIfReady()
    }

    private func fittedSize(for observation: ImageAssetObservation, in viewport: CGSize) -> CGSize {
        let insetW = max(40, viewport.width - 28)
        let insetH = max(40, viewport.height - 28)
        let pw = CGFloat(max(1, observation.preview.pixelWidth))
        let ph = CGFloat(max(1, observation.preview.pixelHeight))
        let scale = min(insetW / pw, insetH / ph)
        return CGSize(width: max(24, pw * scale), height: max(24, ph * scale))
    }

    private var controlHeader: some View {
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                modeButton(.sideBySide, title: L10n.text("Side by Side"), icon: "rectangle.split.2x1")
                if canOverlay {
                    modeButton(.swipe, title: L10n.text("Swipe"), icon: "slider.horizontal.below.rectangle")
                    modeButton(.onionSkin, title: L10n.text("Overlay"), icon: "square.on.square.dashed")
                }
            }
            .padding(2.5)
            .background(LoffoPalette.toolbarControlFill, in: RoundedRectangle(cornerRadius: 7))

            if effectiveMode == .onionSkin {
                HStack(spacing: 6) {
                    Text(L10n.text("Before"))
                        .font(.system(size: 10))
                        .foregroundStyle(LoffoPalette.secondary)
                    Slider(value: $onionOpacity, in: 0...1)
                        .frame(width: 110)
                        .controlSize(.small)
                    Text(L10n.text("After"))
                        .font(.system(size: 10))
                        .foregroundStyle(LoffoPalette.secondary)
                }
            }

            Spacer()

            HStack(spacing: 4) {
                Button {
                    zoomScale = max(0.5, zoomScale - 0.25)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .font(.system(size: 11))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(zoomScale <= 0.5)
                .loffoCursor(.pointingHand)
                .help(L10n.text("Zoom Out"))

                Button {
                    zoomScale = 1.0
                } label: {
                    Text(
                        zoomScale == 1.0
                            ? L10n.text("Fit")
                            : "\(Int((zoomScale * 100).rounded()))%"
                    )
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(LoffoPalette.secondary)
                    .padding(.horizontal, 6)
                    .frame(height: 20)
                    .background(LoffoPalette.toolbarControlFill, in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .loffoCursor(.pointingHand)
                .help(L10n.text("Fit image"))

                Button {
                    zoomScale = min(3.0, zoomScale + 0.25)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 11))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(zoomScale >= 3.0)
                .loffoCursor(.pointingHand)
                .help(L10n.text("Zoom In"))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
    }

    @ViewBuilder private var comparisonCanvas: some View {
        switch effectiveMode {
        case .sideBySide:
            HStack(spacing: 14) {
                imageCard(
                    title: L10n.format("Before (%@)", comparison.baselineLabel),
                    observation: comparison.before,
                    emptyTitle: L10n.text("Added image"),
                    emptySubtitle: L10n.text("Not present in baseline"),
                    accentTone: LoffoPalette.removed,
                    onReady: { id in markBeforeReady(id) })
                imageCard(
                    title: L10n.text("After (Working Tree)"),
                    observation: comparison.after,
                    emptyTitle: L10n.text("Deleted image"),
                    emptySubtitle: L10n.text("Removed from working tree"),
                    accentTone: LoffoPalette.added,
                    onReady: { id in markAfterReady(id) })
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .swipe:
            if let before = comparison.before, let after = comparison.after {
                swipeOverlay(before: before, after: after)
                    .padding(16)
            }

        case .onionSkin:
            if let before = comparison.before, let after = comparison.after {
                onionOverlay(before: before, after: after)
                    .padding(16)
            }
        }
    }

    private func imageCard(
        title: String,
        observation: ImageAssetObservation?,
        emptyTitle: String,
        emptySubtitle: String,
        accentTone: Color,
        onReady: @escaping (ObjectIdentifier) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Circle()
                    .fill(observation == nil ? LoffoPalette.secondary.opacity(0.4) : accentTone)
                    .frame(width: 6, height: 6)
                Text(verbatim: title)
                    .font(LoffoTypography.section)
                    .foregroundStyle(LoffoPalette.secondary)
                    .lineLimit(1)
                Spacer()
                if let observation {
                    Text(
                        verbatim:
                            "\(observation.preview.pixelWidth) × \(observation.preview.pixelHeight)"
                    )
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(LoffoPalette.secondary)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(LoffoPalette.sidebarSurface)

            LoffoPalette.border.frame(height: 0.5)

            ZStack {
                if let observation {
                    CheckerboardBackdrop()
                    GeometryReader { geo in
                        let base = fittedSize(for: observation, in: geo.size)
                        let zoomedW = base.width * zoomScale
                        let zoomedH = base.height * zoomScale
                        LoffoScrollView(axes: zoomScale > 1.0 ? [.horizontal, .vertical] : []) {
                            ZStack {
                                ThumbnailSurface(
                                    observation.preview.thumbnail,
                                    store: store,
                                    label: title,
                                    onReady: { onReady(observation.preview.thumbnail.id) }
                                )
                                .frame(width: zoomedW, height: zoomedH)
                            }
                            .frame(
                                minWidth: max(geo.size.width, zoomedW + 28),
                                minHeight: max(geo.size.height, zoomedH + 28))
                        }
                    }
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "photo")
                            .font(.system(size: 20, weight: .light))
                            .foregroundStyle(LoffoPalette.secondary)
                        Text(verbatim: emptyTitle)
                            .font(LoffoTypography.listEmphasis)
                            .foregroundStyle(LoffoPalette.text)
                        Text(verbatim: emptySubtitle)
                            .font(LoffoTypography.metadata)
                            .foregroundStyle(LoffoPalette.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(LoffoPalette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .circular))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .circular)
                .strokeBorder(LoffoPalette.border, lineWidth: 0.8)
        }
    }

    private func swipeOverlay(
        before: ImageAssetObservation, after: ImageAssetObservation
    ) -> some View {
        GeometryReader { geo in
            let w = max(60, geo.size.width)
            let h = max(60, geo.size.height)
            let dividerX = w * swipeFraction
            let base = fittedSize(for: after, in: geo.size)
            let zoomedW = base.width * zoomScale
            let zoomedH = base.height * zoomScale
            let canvasW = max(w, zoomedW + 32)
            let canvasH = max(h, zoomedH + 32)
            ZStack {
                CheckerboardBackdrop()

                LoffoScrollView(axes: zoomScale > 1.0 ? [.horizontal, .vertical] : []) {
                    ZStack {
                        ThumbnailSurface(
                            after.preview.thumbnail,
                            store: store,
                            label: L10n.text("After"),
                            onReady: { markAfterReady(after.preview.thumbnail.id) }
                        )
                        .frame(width: zoomedW, height: zoomedH)

                        ThumbnailSurface(
                            before.preview.thumbnail,
                            store: store,
                            label: L10n.text("Before"),
                            onReady: { markBeforeReady(before.preview.thumbnail.id) }
                        )
                        .frame(width: zoomedW, height: zoomedH)
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: canvasW * swipeFraction, height: canvasH)
                        }
                    }
                    .frame(width: canvasW, height: canvasH)
                }

                // Draggable vertical split handle
                ZStack {
                    Rectangle()
                        .fill(LoffoPalette.accent)
                        .frame(width: 2, height: h)
                    Circle()
                        .fill(LoffoPalette.elevatedSurface)
                        .frame(width: 26, height: 26)
                        .overlay {
                            Circle().strokeBorder(LoffoPalette.accent, lineWidth: 1.5)
                        }
                        .overlay {
                            Image(systemName: "arrow.left.and.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(LoffoPalette.accent)
                        }
                        .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
                }
                .position(x: dividerX, y: h / 2)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("swipeContainer"))
                        .onChanged { value in
                            swipeFraction = min(max(0.02, value.location.x / w), 0.98)
                        }
                )
            }
            .coordinateSpace(name: "swipeContainer")
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if zoomScale <= 1.0 {
                            swipeFraction = min(max(0.02, value.location.x / w), 0.98)
                        }
                    }
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .circular))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .circular)
                    .strokeBorder(LoffoPalette.border, lineWidth: 0.8)
            }
        }
    }

    private func onionOverlay(
        before: ImageAssetObservation, after: ImageAssetObservation
    ) -> some View {
        GeometryReader { geo in
            let base = fittedSize(for: after, in: geo.size)
            let zoomedW = base.width * zoomScale
            let zoomedH = base.height * zoomScale
            ZStack {
                CheckerboardBackdrop()
                LoffoScrollView(axes: zoomScale > 1.0 ? [.horizontal, .vertical] : []) {
                    ZStack {
                        ThumbnailSurface(
                            before.preview.thumbnail,
                            store: store,
                            label: L10n.text("Before"),
                            onReady: { markBeforeReady(before.preview.thumbnail.id) }
                        )
                        .frame(width: zoomedW, height: zoomedH)
                        .opacity(1.0 - onionOpacity * 0.5)

                        ThumbnailSurface(
                            after.preview.thumbnail,
                            store: store,
                            label: L10n.text("After"),
                            onReady: { markAfterReady(after.preview.thumbnail.id) }
                        )
                        .frame(width: zoomedW, height: zoomedH)
                        .opacity(onionOpacity)
                    }
                    .frame(
                        minWidth: max(geo.size.width, zoomedW + 32),
                        minHeight: max(geo.size.height, zoomedH + 32))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .circular))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .circular)
                    .strokeBorder(LoffoPalette.border, lineWidth: 0.8)
            }
        }
    }

    private var metadataFooter: some View {
        let formatLabel =
            path.map { URL(fileURLWithPath: $0).pathExtension.uppercased() }
            .flatMap { $0.isEmpty ? nil : $0 } ?? "IMAGE"
        return HStack(spacing: 14) {
            Text(verbatim: formatLabel)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(LoffoPalette.toolbarControlFill, in: RoundedRectangle(cornerRadius: 4))

            if let before = comparison.before {
                Text(
                    verbatim:
                        "\(L10n.text("Before")): \(before.preview.pixelWidth)×\(before.preview.pixelHeight) · \(formatBytes(before.byteCount))"
                )
            } else {
                Text(L10n.text("Before: none"))
            }

            Image(systemName: "arrow.right")
                .font(.system(size: 9))

            if let after = comparison.after {
                Text(
                    verbatim:
                        "\(L10n.text("After")): \(after.preview.pixelWidth)×\(after.preview.pixelHeight) · \(formatBytes(after.byteCount))"
                )
            } else {
                Text(L10n.text("After: deleted"))
            }

            if let before = comparison.before, let after = comparison.after {
                let delta = after.byteCount - before.byteCount
                if comparison.isByteIdentical {
                    Text(L10n.text("Identical bytes"))
                        .foregroundStyle(LoffoPalette.secondary)
                } else {
                    let sign = delta >= 0 ? "+" : "−"
                    Text(verbatim: "\(sign)\(formatBytes(abs(delta)))")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(delta <= 0 ? LoffoPalette.added : LoffoPalette.modified)
                }
            }

            Spacer()
        }
        .font(LoffoTypography.metadata)
        .foregroundStyle(LoffoPalette.secondary)
        .padding(.horizontal, 14)
        .frame(height: 30)
    }

    private func modeButton(_ target: Mode, title: String, icon: String) -> some View {
        let active = effectiveMode == target
        return Button {
            mode = target
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5))
                Text(verbatim: title)
                    .font(.system(size: 11, weight: active ? .semibold : .regular))
            }
            .foregroundStyle(active ? LoffoPalette.accent : LoffoPalette.secondary)
            .padding(.horizontal, 8)
            .frame(height: 23)
            .background(
                active ? LoffoPalette.elevatedSurface : .clear,
                in: RoundedRectangle(cornerRadius: 5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
    }

    private func formatBytes(_ bytes: Int) -> String {
        if bytes < 1_024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1_024.0
        if kb < 1_024 { return String(format: "%.1f KB", kb) }
        return String(format: "%.2f MB", kb / 1_024.0)
    }
}

private struct CheckerboardBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 12
            let light =
                colorScheme == .dark
                ? Color(white: 0.13) : Color(white: 0.975)
            let dark =
                colorScheme == .dark
                ? Color(white: 0.105) : Color(white: 0.945)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(light))
            let cols = Int(ceil(size.width / cell))
            let rows = Int(ceil(size.height / cell))
            var squares = Path()
            for r in 0..<rows {
                for c in 0..<cols where (r + c) % 2 == 1 {
                    squares.addRect(
                        CGRect(x: CGFloat(c) * cell, y: CGFloat(r) * cell, width: cell, height: cell))
                }
            }
            context.fill(squares, with: .color(dark))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
