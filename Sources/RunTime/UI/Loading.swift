import AppKit
import SwiftUI

/// 도는 호. 회전은 Core Animation이 맡아 화면을 다시 그리지 않는다.
struct Spinner: View {
    var size: CGFloat = 14
    var tint: Color = WL.muted
    var label = "받는 중"

    var body: some View {
        SpinnerLayer(size: size, tint: NSColor(tint))
            .frame(width: size, height: size)
            .accessibilityElement()
            .accessibilityLabel(label)
    }
}

private struct SpinnerLayer: NSViewRepresentable {
    let size: CGFloat
    let tint: NSColor

    func makeNSView(context: Context) -> SpinnerNSView { SpinnerNSView() }

    func updateNSView(_ view: SpinnerNSView, context: Context) { view.tint = tint }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SpinnerNSView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }
}

private final class SpinnerNSView: NSView {
    private let arc = CAShapeLayer()
    var tint = NSColor.secondaryLabelColor { didSet { needsLayout = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        arc.fillColor = nil
        arc.lineCap = .round
        layer?.addSublayer(arc)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height)
        let line = max(1.5, side / 9)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        arc.position = CGPoint(x: bounds.midX, y: bounds.midY)
        arc.lineWidth = line
        arc.path = CGPath(ellipseIn: arc.bounds.insetBy(dx: line / 2, dy: line / 2), transform: nil)
        arc.strokeEnd = 0.7
        effectiveAppearance.performAsCurrentDrawingAppearance { arc.strokeColor = tint.cgColor }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// 창에서 떨어지면 애니메이션이 지워져 붙을 때마다 다시 건다.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        arc.removeAllAnimations()
        guard window != nil else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            arc.add(Pulse.animation(from: 1, to: 0.4), forKey: "pulse")
        } else {
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = -2 * Double.pi
            turn.duration = 0.9
            turn.repeatCount = .infinity
            arc.add(turn, forKey: "turn")
        }
    }
}

private enum Pulse {
    static func animation(from: Double, to: Double) -> CABasicAnimation {
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = from
        pulse.toValue = to
        pulse.duration = 0.9
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        return pulse
    }
}

/// 빈 칸 가운데의 받는 중 표시.
struct LoadingNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        VStack(spacing: 10) {
            Spinner(size: 18, label: text)
            Text(text).font(WL.meta).foregroundStyle(WL.muted).multilineTextAlignment(.center).accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .appearsLate()
    }
}

/// 목록이 올 자리에 까는 옅은 줄.
struct SkeletonList: View {
    enum Style { case line, twoLines, paragraph, tile }

    var style: Style = .line
    var rowHeight: CGFloat = 36
    var inset: CGFloat = 20
    var label = "목록을 받는 중"

    var body: some View {
        SkeletonLayer(style: style, rowHeight: rowHeight, inset: inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement()
            .accessibilityLabel(label)
            .appearsLate()
    }
}

private struct SkeletonLayer: NSViewRepresentable {
    let style: SkeletonList.Style
    let rowHeight: CGFloat
    let inset: CGFloat

    func makeNSView(context: Context) -> SkeletonNSView { SkeletonNSView() }

    func updateNSView(_ view: SkeletonNSView, context: Context) {
        view.style = style
        view.rowHeight = rowHeight
        view.inset = inset
        view.needsLayout = true
    }
}

private final class SkeletonNSView: NSView {
    var style = SkeletonList.Style.line
    var rowHeight: CGFloat = 36
    var inset: CGFloat = 20
    /// 줄마다 글 길이가 다른 것처럼 보이게 하는 너비 비율. 무작위로 두면 그릴 때마다 흔들린다.
    private static let widths: [CGFloat] = [0.62, 0.48, 0.74, 0.55, 0.68, 0.42, 0.58]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        var fill = NSColor.labelColor.cgColor
        // 어두운 바탕에서는 같은 세기가 더 묻힌다
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance { fill = NSColor.labelColor.withAlphaComponent(dark ? 0.14 : 0.08).cgColor }
        if style == .tile {
            let side = min(bounds.width, bounds.height) * 0.72
            bar(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side, radius: WL.outer, fill, 1)
            CATransaction.commit()
            return
        }
        let width = max(bounds.width - inset * 2, 0)
        let rows = min(Int(bounds.height / max(rowHeight, 1)), 12)
        for row in 0..<max(rows, 0) {
            let share = Self.widths[row % Self.widths.count]
            let top = CGFloat(row) * rowHeight
            // 아래로 갈수록 옅게 해 목록이 어디서 끝나는지 정해 보이지 않게 한다
            let opacity = Float(1 - Double(row) / Double(max(rows, 1)) * 0.75)
            switch style {
            case .line:
                bar(x: inset, y: top + rowHeight / 2 - 5, width: 44, height: 10, fill, opacity)
                bar(x: inset + 60, y: top + rowHeight / 2 - 5, width: max(width - 60, 0) * share, height: 10, fill, opacity)
            case .twoLines:
                bar(x: inset, y: top + rowHeight / 2 - 13, width: width * share, height: 10, fill, opacity)
                bar(x: inset, y: top + rowHeight / 2 + 4, width: width * share * 0.6, height: 8, fill, opacity * 0.7)
            case .paragraph:
                bar(x: inset, y: top + rowHeight / 2 - 5, width: row == 0 ? width * 0.4 : width * min(share + 0.25, 1), height: 10,
                    fill, opacity)
            case .tile: break
            }
        }
        CATransaction.commit()
    }

    private func bar(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, radius: CGFloat = 3, _ fill: CGColor, _ opacity: Float) {
        let bar = CALayer()
        bar.frame = CGRect(x: x, y: y, width: width, height: height)
        bar.cornerRadius = radius
        bar.backgroundColor = fill
        bar.opacity = opacity
        layer?.addSublayer(bar)
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        // 위에서 아래로 물결처럼 흐르게 줄마다 늦춘다. 한꺼번에 깜빡이면 화면이 점멸하는 것처럼 보인다
        let pulse = Pulse.animation(from: Double(opacity), to: Double(opacity) * 0.45)
        pulse.timeOffset = -Double(y / max(rowHeight, 1)) * 0.12 + 1.8
        bar.add(pulse, forKey: "pulse")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 창에서 떨어지면 애니메이션이 지워져 줄을 다시 만든다
        needsLayout = true
    }
}

extension View {
    /// 금방 끝나는 일에 표시가 번쩍이지 않게 잠깐 기다렸다 보인다. 자리는 처음부터 차지한다.
    func appearsLate(after seconds: Double = 0.3) -> some View { modifier(LateAppearance(seconds: seconds)) }
}

private struct LateAppearance: ViewModifier {
    let seconds: Double
    @StateObject private var shown = HoverFlag()

    func body(content: Content) -> some View {
        content
            .opacity(shown.on ? 1 : 0)
            .task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) { shown.on = true }
            }
    }
}
