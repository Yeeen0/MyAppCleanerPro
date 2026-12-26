import SwiftUI
import AppKit
import SharedCore

/// DaisyDisk-style interactive 2-ring Sunburst built over the same unified `DiskTreeNode` data.
/// Supports drill-down on click, center-button drill-up, ⌘-click to basket, and bidirectional hover sync.
struct SunburstView: View {
    let rootTitle: String
    let totalBytes: Int64
    let canGoUp: Bool
    let nodes: [DiskTreeNode]
    let treeVersion: Int
    let filterKey: String
    var comparisons: [String: DiskSliceComparison] = [:]
    var showSliceOverlay: Bool = false
    let isInBasket: (DiskTreeNode) -> Bool
    let onGoUp: () -> Void
    let onOpen: (DiskTreeNode) -> Void
    let onToggleBasket: (DiskTreeNode) -> Void
    let onExpandOther: () -> Void
    @Binding var hoveredID: String?

    @State private var isHoveringCenter: Bool = false
    @State private var memo = SunburstLayoutMemo()

    private var segments: [SunburstSegment] {
        memo.segments(version: treeVersion, filterKey: filterKey, nodes: nodes)
    }

    private var hoveredSegment: SunburstSegment? {
        guard let hoveredID else { return nil }
        return segments.first { $0.kind.id == hoveredID }
    }

    var body: some View {
        let segs = segments
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)
            let outerRadius = max(40, side * 0.46)
            let centerRadius = outerRadius * 0.40
            let ringWidth = (outerRadius - centerRadius) / 2.0

            ZStack {
                Canvas { context, _ in
                    for seg in segs {
                        draw(seg, center: center, centerRadius: centerRadius, ringWidth: ringWidth, in: &context)
                    }
                    // Subtle center ring border
                    let hole = Path(ellipseIn: CGRect(
                        x: center.x - centerRadius + 1,
                        y: center.y - centerRadius + 1,
                        width: (centerRadius - 1) * 2,
                        height: (centerRadius - 1) * 2
                    ))
                    context.stroke(hole, with: .color(Color.primary.opacity(isHoveringCenter && canGoUp ? 0.28 : 0.1)), lineWidth: 1.2)
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let pt):
                        let dx = pt.x - center.x
                        let dy = pt.y - center.y
                        let dist = hypot(dx, dy)
                        if dist < centerRadius {
                            hoveredID = nil
                            isHoveringCenter = true
                        } else {
                            isHoveringCenter = false
                            hoveredID = SunburstLayout.hitTest(
                                dx: dx, dy: dy,
                                centerRadius: centerRadius,
                                ringWidth: ringWidth,
                                segments: segs
                            )?.kind.id
                        }
                    case .ended:
                        hoveredID = nil
                        isHoveringCenter = false
                    }
                }
                .gesture(SpatialTapGesture().onEnded { value in
                    let dx = value.location.x - center.x
                    let dy = value.location.y - center.y
                    if hypot(dx, dy) < centerRadius {
                        if canGoUp { onGoUp() }
                        return
                    }
                    guard let hit = SunburstLayout.hitTest(
                        dx: dx, dy: dy,
                        centerRadius: centerRadius,
                        ringWidth: ringWidth,
                        segments: segs
                    ) else { return }
                    switch hit.kind {
                    case .other:
                        onExpandOther()
                    case .node(let node):
                        if NSEvent.modifierFlags.contains(.command) || !node.isDirectory {
                            onToggleBasket(node)
                        } else {
                            onOpen(node)
                        }
                    }
                })

                // Center summary / back control
                centerSummary(radius: centerRadius)
                    .allowsHitTesting(false)
            }
        }
        .focusable()
        .onKeyPress(.return) {
            if let seg = hoveredSegment {
                switch seg.kind {
                case .node(let n) where n.isDirectory:
                    onOpen(n)
                    return .handled
                case .other:
                    onExpandOther()
                    return .handled
                default:
                    break
                }
            }
            if canGoUp {
                onGoUp()
                return .handled
            }
            return .ignored
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Кольцевая карта диска: \(rootTitle), \(RUFormat.bytes(totalBytes))")
        .accessibilityHint("Нажмите Enter, чтобы перейти к выбранному сектору или подняться на уровень выше, либо используйте список справа")
    }

    private func centerSummary(radius: CGFloat) -> some View {
        let maxDiameter = max(60, radius * 1.72)
        return VStack(spacing: 3) {
            if let seg = hoveredSegment {
                Text(seg.kind.title)
                    .font(.caption.weight(.bold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                if showSliceOverlay, case .node(let node) = seg.kind,
                   let comp = comparisons[node.url.standardizedFileURL.path], comp.isGrowth {
                    Text("+\(RUFormat.bytes(comp.deltaBytes))")
                        .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color(srgbHex: 0x62DDC4))
                    Text("\(RUFormat.bytes(comp.beforeBytes)) → \(RUFormat.bytes(comp.afterBytes))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text(RUFormat.bytes(seg.kind.bytes))
                        .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
                    Text(String(format: "%.1f%%", seg.sharePercent))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } else {
                if canGoUp && isHoveringCenter {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                    Text("На уровень выше")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                } else {
                    Text(rootTitle)
                        .font(.caption.weight(.semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    Text(RUFormat.bytes(totalBytes))
                        .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                    if canGoUp {
                        Text("Клик в центр — назад")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .frame(maxWidth: maxDiameter)
    }

    private func draw(
        _ seg: SunburstSegment,
        center: CGPoint,
        centerRadius: Double,
        ringWidth: Double,
        in context: inout GraphicsContext
    ) {
        let rInner = centerRadius + Double(seg.ring) * ringWidth + 1.5
        let rOuter = centerRadius + Double(seg.ring + 1) * ringWidth - 1.5
        guard rOuter > rInner else { return }

        // Convert clockwise-from-top radians to SwiftUI Path radians (0 = 3 o'clock, clockwise = positive in flipped Y).
        let start = Angle(radians: seg.startAngle - Double.pi / 2.0)
        let end = Angle(radians: seg.endAngle - Double.pi / 2.0)

        var path = Path()
        path.addArc(center: center, radius: rOuter, startAngle: start, endAngle: end, clockwise: false)
        path.addArc(center: center, radius: rInner, startAngle: end, endAngle: start, clockwise: true)
        path.closeSubpath()

        let isHovered = (hoveredID == seg.kind.id)
        let baseColor: Color
        let isPicked: Bool
        switch seg.kind {
        case .node(let node):
            baseColor = DiskItemKind(node).color
            isPicked = isInBasket(node)
        case .other:
            baseColor = .secondary
            isPicked = false
        }

        let ringDim = seg.ring == 0 ? 1.0 : 0.80
        let opacity = isHovered ? 0.96 : (0.82 * ringDim)
        context.fill(path, with: .color(baseColor.opacity(opacity)))

        // Signature v4.0 "Срез" radial tick + diagonal hatching on grown sector (Replay-Fullscreen-Dark.png)
        if showSliceOverlay, seg.ring == 0, case .node(let node) = seg.kind,
           let comp = comparisons[node.url.standardizedFileURL.path],
           let ratio = comp.cutRatio {
            let span = seg.endAngle - seg.startAngle
            let cutRad = seg.startAngle + span * ratio - Double.pi / 2.0
            let endRad = seg.endAngle - Double.pi / 2.0
            var growthWedge = Path()
            growthWedge.addArc(center: center, radius: rOuter, startAngle: Angle(radians: cutRad), endAngle: Angle(radians: endRad), clockwise: false)
            growthWedge.addArc(center: center, radius: rInner, startAngle: Angle(radians: endRad), endAngle: Angle(radians: cutRad), clockwise: true)
            growthWedge.closeSubpath()

            context.drawLayer { layer in
                layer.clip(to: growthWedge)
                let box = growthWedge.boundingRect
                var hatch = Path()
                var x = box.minX - box.height
                while x < box.maxX + box.height {
                    hatch.move(to: CGPoint(x: x, y: box.maxY))
                    hatch.addLine(to: CGPoint(x: x + box.height, y: box.minY))
                    x += 6.5
                }
                layer.stroke(hatch, with: .color(Color.white.opacity(0.28)), lineWidth: 1.0)
            }

            let pIn = CGPoint(x: center.x + CGFloat(cos(cutRad) * (rInner - 2)), y: center.y + CGFloat(sin(cutRad) * (rInner - 2)))
            let pOut = CGPoint(x: center.x + CGFloat(cos(cutRad) * (rOuter + 3)), y: center.y + CGFloat(sin(cutRad) * (rOuter + 3)))
            var cutLine = Path()
            cutLine.move(to: pIn)
            cutLine.addLine(to: pOut)
            context.stroke(cutLine, with: .color(.white), lineWidth: 2.0)

            let midR = (rInner + rOuter) / 2.0
            let dotCenter = CGPoint(x: center.x + CGFloat(cos(cutRad) * midR), y: center.y + CGFloat(sin(cutRad) * midR))
            let dot = Path(ellipseIn: CGRect(x: dotCenter.x - 3.5, y: dotCenter.y - 3.5, width: 7, height: 7))
            context.fill(dot, with: .color(.white))
        }

        context.stroke(
            path,
            with: .color(isPicked ? .red : (isHovered ? .white.opacity(0.95) : .white.opacity(0.22))),
            lineWidth: isPicked ? 2.6 : (isHovered ? 2.0 : 0.9)
        )
    }
}
