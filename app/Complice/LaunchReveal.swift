import SwiftUI

/// The opening of a cold launch. It starts as the launch screen (the two hearts in white on
/// black), so there's no flash. The hearts tuck in, turn into a window onto the app, and grow
/// until the whole app shows, all in about 0.7 s. With Reduce Motion the black simply fades.
struct LaunchReveal<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The hearts' size: 1 is the launch screen's.
    @State private var scale: CGFloat = 1
    /// 0: white hearts on black, as at launch. 1: the hearts are a window onto the app.
    @State private var open: CGFloat = 0
    @State private var coverOpacity: Double = 1
    @State private var contentScale: CGFloat = 1.06
    @State private var done = false

    var body: some View {
        content
            .scaleEffect(done ? 1 : contentScale)
            .overlay {
                if !done { cover.allowsHitTesting(false) }
            }
            .task { await reveal() }
    }

    private var cover: some View {
        ZStack {
            HeartsWindow(scale: scale, cutOut: true).fill(.black, style: FillStyle(eoFill: true))
            // Plugs the window until it opens; a hair wider, so no seam shows at the launch frame.
            HeartsWindow(scale: scale, cutOut: false).fill(.black).opacity(1 - open)
            HeartsWindow(scale: scale, cutOut: false).stroke(.black, lineWidth: 2).opacity(1 - open)
            Image("LaunchLogo")
                .resizable()
                .frame(width: HeartsWindow.side, height: HeartsWindow.side)
                .scaleEffect(scale, anchor: HeartsWindow.anchor)
                .opacity(1 - open)
        }
        .opacity(coverOpacity)
        .ignoresSafeArea()
    }

    private func reveal() async {
        guard !done else { return }
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.25)) {
                coverOpacity = 0
                contentScale = 1
            } completion: { done = true }
            return
        }
        withAnimation(.easeInOut(duration: 0.18)) { scale = 0.86 }
        try? await Task.sleep(for: .seconds(0.18))
        withAnimation(.easeOut(duration: 0.12)) { open = 1 }
        withAnimation(.easeIn(duration: 0.45)) { scale = 40 }
        withAnimation(.easeOut(duration: 0.5)) { contentScale = 1 }
        withAnimation(.easeOut(duration: 0.15).delay(0.3)) { coverOpacity = 0 } completion: { done = true }
    }
}

/// The two hearts of the app icon (tools/make-icon.swift), in the launch logo's 120 pt square at
/// the middle of the screen, grown by `scale` around their middle. `cutOut`
/// gives the whole screen with the hearts cut out of it (fill it even-odd); otherwise just the hearts.
struct HeartsWindow: Shape {
    var scale: CGFloat
    var cutOut: Bool

    /// The launch logo's size, in points (Assets: LaunchLogo).
    static let side: CGFloat = 120
    /// Where the hearts grow from: the middle of the two, inside both, so the window spreads evenly.
    static let anchor = UnitPoint(x: 503.0 / 1024, y: 501.0 / 1024)

    var animatableData: CGFloat {
        get { scale }
        set { scale = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let side = Self.side
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        let anchor = CGPoint(x: origin.x + Self.anchor.x * side, y: origin.y + Self.anchor.y * side)
        // Icon pixels → points in the logo's square → grown around the anchor.
        let transform = CGAffineTransform(scaleX: side / 1024, y: side / 1024)
            .concatenating(CGAffineTransform(translationX: origin.x, y: origin.y))
            .concatenating(CGAffineTransform(translationX: -anchor.x, y: -anchor.y))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: anchor.x, y: anchor.y))

        let hearts = Self.hearts.applying(transform)

        guard cutOut else { return hearts }
        var path = Path(rect.insetBy(dx: -1, dy: -1))
        path.addPath(hearts)
        return path
    }

    /// Both hearts as one shape, in icon pixels. The back heart is an outline in the icon: the
    /// window takes it with its stroke, filled.
    private static let hearts: Path = {
        let back = heart(x: 190, y: 250, w: 430)
        let backStroke = back.strokedPath(StrokeStyle(lineWidth: 28, lineJoin: .round))
        return back.union(backStroke).union(heart(x: 400, y: 380, w: 430))
    }()

    /// A heart of width `w` whose bounding box starts at (x, y), in icon pixels: make-icon.swift's path.
    private static func heart(x: CGFloat, y: CGFloat, w: CGFloat) -> Path {
        let h = w * 0.9
        var p = Path()
        p.move(to: CGPoint(x: x + w / 2, y: y + h))
        p.addCurve(to: CGPoint(x: x, y: y + h * 0.3),
                   control1: CGPoint(x: x + w * 0.2, y: y + h * 0.75), control2: CGPoint(x: x, y: y + h * 0.55))
        p.addArc(center: CGPoint(x: x + w * 0.25, y: y + h * 0.3), radius: w * 0.25,
                 startAngle: .radians(.pi), endAngle: .radians(0), clockwise: false)
        p.addArc(center: CGPoint(x: x + w * 0.75, y: y + h * 0.3), radius: w * 0.25,
                 startAngle: .radians(.pi), endAngle: .radians(0), clockwise: false)
        p.addCurve(to: CGPoint(x: x + w / 2, y: y + h),
                   control1: CGPoint(x: x + w, y: y + h * 0.55), control2: CGPoint(x: x + w * 0.8, y: y + h * 0.75))
        p.closeSubpath()
        return p
    }
}
