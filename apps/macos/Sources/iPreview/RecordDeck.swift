import CoreGraphics
import SwiftUI

public struct RecordDeck: View {
    public let artwork: CGImage?
    public let isPlaying: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pausedAngle = 0.0
    @State private var spinStart: Date?

    private static let discCenter = CGPoint(x: 184, y: 176)
    private static let pivotCenter = CGPoint(x: 368, y: 72)

    public init(artwork: CGImage? = nil, isPlaying: Bool = false) {
        self.artwork = artwork
        self.isPlaying = isPlaying
    }

    private var isDark: Bool { colorScheme == .dark }
    private var shouldSpin: Bool { isPlaying && !reduceMotion }

    public var body: some View {
        GeometryReader { proxy in
            let scale = max(0.001, min(proxy.size.width / 440, proxy.size.height / 360))
            let p = Palette(isDark: isDark)
            ZStack {
                Canvas { ctx, size in
                    ctx.scaleBy(x: size.width / 440, y: size.height / 360)
                    drawStaticDeck(in: &ctx, p: p, isDark: isDark)
                }
                ZStack {
                    TimelineView(.animation(paused: !shouldSpin)) { timeline in
                        let angle = shouldSpin
                            ? (pausedAngle + max(0, timeline.date.timeIntervalSince(spinStart ?? timeline.date)) * 45)
                                .truncatingRemainder(dividingBy: 360)
                            : pausedAngle
                        labelView(p: p).rotationEffect(.degrees(angle))
                    }
                    .position(Self.discCenter)

                    spindleView(p: p)
                        .position(Self.discCenter)

                    TonearmOverlay(
                        isPlaying: isPlaying,
                        isDark: isDark,
                        reduceMotion: reduceMotion,
                        pivot: Self.pivotCenter,
                        p: p
                    )
                }
                .frame(width: 440, height: 360)
                .scaleEffect(scale)
            }
            .frame(width: 440 * scale, height: 360 * scale)
            .position(x: proxy.size.width * 0.5, y: proxy.size.height * 0.5)
        }
        .frame(idealWidth: 440, idealHeight: 360)
        .aspectRatio(440.0 / 360.0, contentMode: .fit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: shouldSpin, initial: true) { _, active in
            if active {
                spinStart = spinStart ?? Date()
            } else {
                freezeSpin()
            }
        }
        .onDisappear { freezeSpin() }
    }

    @ViewBuilder
    private func labelView(p: Palette) -> some View {
        Group {
            if let artwork, artwork.width > 0, artwork.height > 0 {
                Image(decorative: artwork, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [p.labelFallback[0], p.labelFallback[1], p.labelFallback[2]],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Circle()
                        .stroke(.white.opacity(0.14), lineWidth: 0.75)
                        .padding(10)
                    Circle()
                        .stroke(.black.opacity(0.22), lineWidth: 0.75)
                        .padding(22)
                    Circle()
                        .stroke(.white.opacity(0.10), lineWidth: 0.65)
                        .padding(32)
                }
            }
        }
        .frame(width: 98, height: 98)
        .clipShape(Circle())
        .overlay(
            Circle()
                .inset(by: 0.75)
                .stroke(.black.opacity(0.42), lineWidth: 1.5)
        )
        .overlay(
            Circle()
                .stroke(.white.opacity(isDark ? 0.10 : 0.14), lineWidth: 0.8)
        )
    }

    private func spindleView(p: Palette) -> some View {
        ZStack {
            Circle()
                .fill(.black.opacity(0.62))
                .frame(width: 12.5, height: 12.5)
            Circle()
                .fill(
                    RadialGradient(
                        colors: [p.metal[0], p.metal[1], p.metal[2]],
                        center: .init(x: 0.34, y: 0.32),
                        startRadius: 0.4,
                        endRadius: 5.5
                    )
                )
                .overlay(Circle().stroke(.black.opacity(0.55), lineWidth: 0.6))
                .overlay(Circle().inset(by: 1.8).stroke(.white.opacity(0.32), lineWidth: 0.5))
                .frame(width: 9.5, height: 9.5)
                .shadow(color: .black.opacity(0.65), radius: 1.8, x: 1.0, y: 1.5)
        }
    }

    private func freezeSpin() {
        guard let start = spinStart else { return }
        pausedAngle = (pausedAngle + max(0, Date().timeIntervalSince(start)) * 45)
            .truncatingRemainder(dividingBy: 360)
        spinStart = nil
    }
}

private struct Palette: Sendable {
    let plinth, platter, metal, head, labelFallback: [Color]
    let plinthSpec, plinthBorder, plinthShadow, plinthAmbientShadow: Color
    let lip, well, stylus, fingerLift: Color
    let grooveAlpha, specPrimary, specSecondary: Double

    init(isDark: Bool) {
        let c = { (r: Double, g: Double, b: Double) in Color(red: r, green: g, blue: b) }
        plinth = isDark
            ? [c(0.195, 0.200, 0.215), c(0.148, 0.153, 0.166), c(0.105, 0.110, 0.120)]
            : [c(0.215, 0.220, 0.236), c(0.162, 0.167, 0.181), c(0.114, 0.119, 0.130)]
        platter = [c(0.275, 0.285, 0.305), c(0.145, 0.150, 0.164), c(0.082, 0.086, 0.094)]
        metal = [c(0.86, 0.875, 0.90), c(0.54, 0.56, 0.595), c(0.25, 0.265, 0.285)]
        head = [c(0.82, 0.835, 0.86), c(0.62, 0.64, 0.675), c(0.38, 0.40, 0.43)]
        labelFallback = [c(0.24, 0.27, 0.42), c(0.35, 0.33, 0.44), c(0.76, 0.49, 0.36)]
        plinthSpec = .white.opacity(isDark ? 0.14 : 0.22)
        plinthBorder = .black.opacity(isDark ? 0.72 : 0.60)
        plinthShadow = .black.opacity(isDark ? 0.66 : 0.36)
        plinthAmbientShadow = .black.opacity(isDark ? 0.45 : 0.22)
        lip = .black.opacity(0.78)
        well = c(0.068, 0.071, 0.078)
        stylus = c(0.78, 0.62, 0.46)
        fingerLift = c(0.76, 0.78, 0.81)
        grooveAlpha = isDark ? 0.048 : 0.055
        specPrimary = isDark ? 0.185 : 0.21
        specSecondary = isDark ? 0.125 : 0.145
    }
}

private func drawStaticDeck(in ctx: inout GraphicsContext, p: Palette, isDark: Bool) {
    let plinthRect = CGRect(x: 10, y: 14, width: 420, height: 324)
    let plinthPath = Path(roundedRect: plinthRect, cornerRadius: 15, style: .continuous)

    // Grounded ambient and contact shadows
    ctx.drawLayer { shadow in
        shadow.addFilter(.shadow(color: p.plinthAmbientShadow, radius: 11, x: 0, y: 8))
        shadow.fill(plinthPath, with: .color(p.plinth[2]))
    }
    ctx.drawLayer { shadow in
        shadow.addFilter(.shadow(color: p.plinthShadow, radius: 3.5, x: 0, y: 3))
        shadow.fill(plinthPath, with: .color(p.plinth[2]))
    }

    // Two subtle machined feet peeking below bottom corners
    for footX in [32.0, 376.0] {
        let footRect = CGRect(x: footX, y: 332, width: 32, height: 13)
        let footPath = Path(roundedRect: footRect, cornerRadius: 5.5, style: .continuous)
        ctx.drawLayer { footShadow in
            footShadow.addFilter(.shadow(color: .black.opacity(isDark ? 0.55 : 0.32), radius: 3.5, x: 0, y: 2.5))
            footShadow.fill(footPath, with: .color(Color(red: 0.08, green: 0.085, blue: 0.095)))
        }
        ctx.fill(
            footPath,
            with: .linearGradient(
                Gradient(colors: [
                    Color(red: 0.24, green: 0.25, blue: 0.27),
                    Color(red: 0.10, green: 0.105, blue: 0.115),
                    Color(red: 0.18, green: 0.19, blue: 0.21),
                ]),
                startPoint: .init(x: footX, y: 338),
                endPoint: .init(x: footX + 32, y: 338)
            )
        )
        ctx.stroke(footPath, with: .color(.black.opacity(0.65)), lineWidth: 0.8)
    }

    // Dark brushed graphite plinth body
    ctx.fill(
        plinthPath,
        with: .linearGradient(
            Gradient(stops: [
                .init(color: p.plinth[0], location: 0.0),
                .init(color: p.plinth[1], location: 0.48),
                .init(color: p.plinth[2], location: 1.0),
            ]),
            startPoint: plinthRect.origin,
            endPoint: .init(x: 430, y: 338)
        )
    )

    // Fine horizontal brushed graphite grain and chamfered top highlight
    ctx.drawLayer { brush in
        brush.clip(to: plinthPath)
        for i in 0..<202 {
            let y = 14.8 + Double(i) * 1.6
            let mod = (i * 17 + 5) % 11
            let isBright = i.isMultiple(of: 2)
            let alpha = (isBright ? 0.015 : 0.024) + Double(mod) * 0.0018
            brush.stroke(
                Path {
                    $0.move(to: .init(x: 10, y: y))
                    $0.addLine(to: .init(x: 430, y: y))
                },
                with: .color((isBright ? Color.white : .black).opacity(alpha)),
                lineWidth: 0.72
            )
        }
        // Subtle metallic surface sheen across top-left to lower-right
        brush.fill(
            plinthPath,
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: .white.opacity(0.045), location: 0.0),
                    .init(color: .clear, location: 0.42),
                    .init(color: .black.opacity(0.14), location: 1.0),
                ]),
                startPoint: .init(x: 10, y: 14),
                endPoint: .init(x: 430, y: 338)
            )
        )
        // Top & side chamfer bevel highlight
        brush.stroke(
            Path(roundedRect: plinthRect.insetBy(dx: 0.9, dy: 0.9), cornerRadius: 14.1, style: .continuous),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: p.plinthSpec, location: 0.0),
                    .init(color: p.plinthSpec.opacity(0.28), location: 0.35),
                    .init(color: .clear, location: 0.85),
                ]),
                startPoint: .init(x: 220, y: 14),
                endPoint: .init(x: 220, y: 338)
            ),
            lineWidth: 1.3
        )
    }
    ctx.stroke(plinthPath, with: .color(p.plinthBorder), lineWidth: 1.1)

    // Bottom-left satin metal power/speed knob
    let knobCenter = CGPoint(x: 44, y: 294)
    let knobWell = CGRect(x: knobCenter.x - 13.5, y: knobCenter.y - 13.5, width: 27, height: 27)
    ctx.fill(Path(ellipseIn: knobWell), with: .color(p.well))
    ctx.stroke(Path(ellipseIn: knobWell), with: .color(.white.opacity(0.08)), lineWidth: 0.8)

    let knobBody = CGRect(x: knobCenter.x - 11.2, y: knobCenter.y - 11.2, width: 22.4, height: 22.4)
    ctx.drawLayer { kShadow in
        kShadow.addFilter(.shadow(color: .black.opacity(0.65), radius: 2.8, x: 1.4, y: 2.2))
        kShadow.fill(Path(ellipseIn: knobBody), with: .color(p.metal[2]))
    }
    ctx.fill(
        Path(ellipseIn: knobBody),
        with: .linearGradient(
            Gradient(colors: [p.metal[1], p.metal[2]]),
            startPoint: knobBody.origin,
            endPoint: .init(x: knobBody.maxX, y: knobBody.maxY)
        )
    )
    let knobCap = knobBody.insetBy(dx: 1.8, dy: 1.8)
    ctx.fill(
        Path(ellipseIn: knobCap),
        with: .conicGradient(
            Gradient(stops: [
                .init(color: p.metal[1], location: 0.0),
                .init(color: p.metal[0], location: 0.18),
                .init(color: p.metal[2], location: 0.42),
                .init(color: p.metal[0], location: 0.68),
                .init(color: p.metal[1], location: 1.0),
            ]),
            center: knobCenter
        )
    )
    ctx.stroke(
        Path(ellipseIn: knobCap),
        with: .linearGradient(
            Gradient(colors: [.white.opacity(0.45), .black.opacity(0.4)]),
            startPoint: knobCap.origin,
            endPoint: .init(x: knobCap.maxX, y: knobCap.maxY)
        ),
        lineWidth: 0.8
    )

    // Platter and dark vinyl disc
    let center = CGPoint(x: 184, y: 176)
    let wellRect = CGRect(x: center.x - 153, y: center.y - 153, width: 306, height: 306)
    ctx.fill(Path(ellipseIn: wellRect), with: .color(Color(red: 0.055, green: 0.058, blue: 0.065)))
    ctx.stroke(
        Path(ellipseIn: wellRect),
        with: .linearGradient(
            Gradient(colors: [.black.opacity(0.75), .white.opacity(0.10)]),
            startPoint: wellRect.origin,
            endPoint: .init(x: wellRect.maxX, y: wellRect.maxY)
        ),
        lineWidth: 1.2
    )

    let platterRect = CGRect(x: center.x - 149, y: center.y - 149, width: 298, height: 298)
    ctx.drawLayer { pShadow in
        pShadow.addFilter(.shadow(color: .black.opacity(0.68), radius: 6, x: 1.5, y: 3.5))
        pShadow.fill(Path(ellipseIn: platterRect), with: .color(p.platter[2]))
    }
    ctx.fill(
        Path(ellipseIn: platterRect),
        with: .linearGradient(
            Gradient(stops: [
                .init(color: p.platter[0], location: 0.0),
                .init(color: p.platter[1], location: 0.42),
                .init(color: p.platter[2], location: 0.80),
                .init(color: p.platter[0].opacity(0.85), location: 1.0),
            ]),
            startPoint: platterRect.origin,
            endPoint: .init(x: platterRect.maxX, y: platterRect.maxY)
        )
    )
    ctx.stroke(
        Path(ellipseIn: platterRect.insetBy(dx: 2.2, dy: 2.2)),
        with: .linearGradient(
            Gradient(colors: [.white.opacity(0.22), .clear, .white.opacity(0.12)]),
            startPoint: platterRect.origin,
            endPoint: .init(x: platterRect.maxX, y: platterRect.maxY)
        ),
        lineWidth: 0.9
    )

    let vinylRect = CGRect(x: center.x - 144, y: center.y - 144, width: 288, height: 288)
    let vinylPath = Path(ellipseIn: vinylRect)
    ctx.stroke(Path(ellipseIn: vinylRect.insetBy(dx: -0.9, dy: -0.9)), with: .color(p.lip), lineWidth: 1.8)
    ctx.fill(
        vinylPath,
        with: .radialGradient(
            Gradient(stops: [
                .init(color: Color(red: 0.068, green: 0.071, blue: 0.078), location: 0.0),
                .init(color: Color(red: 0.042, green: 0.044, blue: 0.049), location: 0.55),
                .init(color: Color(red: 0.056, green: 0.059, blue: 0.066), location: 0.92),
                .init(color: Color(red: 0.032, green: 0.034, blue: 0.038), location: 1.0),
            ]),
            center: center,
            startRadius: 49,
            endRadius: 144
        )
    )

    // Close fine concentric grooves + split subtle bow-tie specular highlights
    ctx.drawLayer { grooves in
        let grooveRing = Path {
            $0.addEllipse(in: vinylRect)
            $0.addEllipse(in: CGRect(x: center.x - 49, y: center.y - 49, width: 98, height: 98))
        }
        grooves.clip(to: grooveRing, style: FillStyle(eoFill: true))

        // Playing surface fine grooves from radius 58 to 141
        for step in 0...74 {
            let r = 58.0 + Double(step) * 1.11
            let isTrackGap = abs(r - 81.5) < 1.15 || abs(r - 104.5) < 1.15 || abs(r - 126.5) < 1.15
            if isTrackGap {
                grooves.stroke(
                    Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
                    with: .color(.black.opacity(0.45)),
                    lineWidth: 1.25
                )
            } else {
                let weight = [1.2, 0.42, 0.85, 0.50, 1.05, 0.36, 0.78][step % 7]
                grooves.stroke(
                    Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
                    with: .color(.white.opacity(p.grooveAlpha * weight)),
                    lineWidth: 0.55
                )
            }
        }

        // Subtle deadwax run-out groove
        grooves.stroke(
            Path(ellipseIn: CGRect(x: center.x - 53.5, y: center.y - 53.5, width: 107, height: 107)),
            with: .color(.white.opacity(p.grooveAlpha * 0.45)),
            lineWidth: 0.55
        )

        // Split bow-tie specular highlights (upper-right & opposing lower-left)
        // SwiftUI conicGradient 0.0 is at 3 o'clock (right), increasing clockwise:
        // 0.82..0.96 -> ~1 o'clock to 2:30 (upper-right split highlight)
        // 0.32..0.46 -> ~7 o'clock to 8:30 (lower-left split highlight)
        grooves.fill(
            vinylPath,
            with: .conicGradient(
                Gradient(stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .clear, location: 0.30),
                    .init(color: .white.opacity(p.specSecondary * 0.92), location: 0.355),
                    .init(color: .white.opacity(p.specSecondary * 0.18), location: 0.388),
                    .init(color: .white.opacity(p.specSecondary * 0.68), location: 0.422),
                    .init(color: .clear, location: 0.475),
                    .init(color: .clear, location: 0.79),
                    .init(color: .white.opacity(p.specPrimary), location: 0.852),
                    .init(color: .white.opacity(p.specPrimary * 0.16), location: 0.888),
                    .init(color: .white.opacity(p.specPrimary * 0.74), location: 0.924),
                    .init(color: .clear, location: 0.975),
                    .init(color: .clear, location: 1.0),
                ]),
                center: center
            )
        )
    }

    // Crisp outer vinyl rim highlight
    ctx.stroke(
        Path(ellipseIn: vinylRect.insetBy(dx: 0.7, dy: 0.7)),
        with: .linearGradient(
            Gradient(colors: [.white.opacity(0.16), .clear, .white.opacity(0.09)]),
            startPoint: vinylRect.origin,
            endPoint: .init(x: vinylRect.maxX, y: vinylRect.maxY)
        ),
        lineWidth: 0.95
    )

    // Upper-right satin metal pivot housing well
    let pivot = CGPoint(x: 368, y: 72)
    let baseRect = CGRect(x: pivot.x - 28, y: pivot.y - 28, width: 56, height: 56)
    ctx.drawLayer { bShadow in
        bShadow.addFilter(.shadow(color: .black.opacity(0.55), radius: 4, x: 1, y: 2.5))
        bShadow.fill(Path(ellipseIn: baseRect), with: .color(p.well))
    }
    ctx.fill(
        Path(ellipseIn: baseRect),
        with: .linearGradient(
            Gradient(colors: [Color(red: 0.19, green: 0.20, blue: 0.22), Color(red: 0.08, green: 0.085, blue: 0.095)]),
            startPoint: baseRect.origin,
            endPoint: .init(x: baseRect.maxX, y: baseRect.maxY)
        )
    )
    ctx.stroke(
        Path(ellipseIn: baseRect),
        with: .linearGradient(
            Gradient(colors: [.white.opacity(0.20), .black.opacity(0.70)]),
            startPoint: baseRect.origin,
            endPoint: .init(x: baseRect.maxX, y: baseRect.maxY)
        ),
        lineWidth: 0.9
    )
    let baseWell = baseRect.insetBy(dx: 4.5, dy: 4.5)
    ctx.fill(Path(ellipseIn: baseWell), with: .color(p.well))
    ctx.stroke(Path(ellipseIn: baseWell), with: .color(.white.opacity(0.09)), lineWidth: 0.7)

    // Cueing lever post below-right of pivot base (matches reference)
    let cueCenter = CGPoint(x: 394, y: 106)
    let cueLever = Path {
        $0.move(to: cueCenter)
        $0.addLine(to: .init(x: 394, y: 127))
    }
    ctx.drawLayer { lShadow in
        lShadow.addFilter(.shadow(color: .black.opacity(0.55), radius: 2, x: 1, y: 1.5))
        lShadow.stroke(cueLever, with: .color(p.metal[2]), style: .init(lineWidth: 3.0, lineCap: .round))
    }
    ctx.stroke(
        cueLever,
        with: .linearGradient(
            Gradient(colors: [p.metal[0], p.metal[1], p.metal[2]]),
            startPoint: .init(x: 392.5, y: 106),
            endPoint: .init(x: 395.5, y: 127)
        ),
        style: .init(lineWidth: 2.6, lineCap: .round)
    )
    let cueBase = CGRect(x: cueCenter.x - 6.5, y: cueCenter.y - 6.5, width: 13, height: 13)
    ctx.fill(Path(ellipseIn: cueBase), with: .color(Color(red: 0.11, green: 0.115, blue: 0.125)))
    ctx.stroke(Path(ellipseIn: cueBase), with: .color(.white.opacity(0.14)), lineWidth: 0.75)
    ctx.fill(
        Path(ellipseIn: cueBase.insetBy(dx: 3.4, dy: 3.4)),
        with: .linearGradient(
            Gradient(colors: [p.metal[0], p.metal[2]]),
            startPoint: cueBase.origin,
            endPoint: .init(x: cueBase.maxX, y: cueBase.maxY)
        )
    )

    // Subtle tonearm rest post on right side
    let restRect = CGRect(x: 356, y: 193, width: 12, height: 12)
    ctx.fill(Path(ellipseIn: restRect), with: .color(Color(red: 0.10, green: 0.105, blue: 0.115)))
    ctx.stroke(Path(ellipseIn: restRect), with: .color(.white.opacity(0.12)), lineWidth: 0.7)
    ctx.fill(Path(roundedRect: CGRect(x: 358, y: 196.5, width: 8, height: 5), cornerRadius: 2), with: .color(p.metal[2]))
}

private struct TonearmOverlay: View {
    let isPlaying: Bool
    let isDark: Bool
    let reduceMotion: Bool
    let pivot: CGPoint
    let p: Palette

    var body: some View {
        // Playing-pose geometry pivoted around (368, 72); rotated -23 deg when paused
        let tube = Path {
            $0.move(to: pivot)
            $0.addLine(to: .init(x: 309, y: 214))
            $0.addQuadCurve(to: .init(x: 294, y: 240), control: .init(x: 304, y: 225))
        }
        let stem = Path {
            $0.move(to: pivot)
            $0.addLine(to: .init(x: 380, y: 43))
        }

        ZStack {
            ZStack {
                // Rear counterweight stem and satin cylindrical counterweight
                stem.stroke(p.metal[2], style: .init(lineWidth: 4.0, lineCap: .round))
                RoundedRectangle(cornerRadius: 2.6, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [p.metal[2], p.metal[0], p.metal[1], p.metal[2]],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 2.6, style: .continuous)
                            .stroke(.black.opacity(0.45), lineWidth: 0.65)
                    )
                    .frame(width: 15.5, height: 19)
                    .rotationEffect(.degrees(22.7))
                    .position(x: 379, y: 45.5)

                // Satin metal tonearm tube
                tube.stroke(p.metal[2], style: .init(lineWidth: 5.8, lineCap: .round, lineJoin: .round))
                tube.stroke(
                    LinearGradient(
                        colors: [p.metal[0], p.metal[1], p.metal[2]],
                        startPoint: .init(x: 0.66, y: 0.25),
                        endPoint: .init(x: 0.78, y: 0.62)
                    ),
                    style: .init(lineWidth: 4.8, lineCap: .round, lineJoin: .round)
                )
                tube.stroke(
                    .white.opacity(0.45),
                    style: .init(lineWidth: 1.15, lineCap: .round, lineJoin: .round)
                )

                // Headshell, finger lift, cartridge & stylus tip
                ZStack {
                    // Finger lift protruding to outer right
                    Path {
                        $0.move(to: .init(x: 298, y: 251))
                        $0.addLine(to: .init(x: 306.5, y: 253.5))
                        $0.addLine(to: .init(x: 308.5, y: 255.5))
                    }
                    .stroke(p.fingerLift, style: .init(lineWidth: 1.8, lineCap: .round, lineJoin: .round))

                    // Cartridge & stylus needle at front tip
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Color(red: 0.08, green: 0.085, blue: 0.095))
                        .frame(width: 7.5, height: 6)
                        .position(x: 292, y: 263)

                    Path {
                        $0.move(to: .init(x: 292, y: 265))
                        $0.addLine(to: .init(x: 292, y: 270))
                    }
                    .stroke(p.stylus, style: .init(lineWidth: 1.45, lineCap: .round))

                    // Satin brushed aluminum headshell
                    RoundedRectangle(cornerRadius: 2.0, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [p.head[0], p.head[1], p.head[2]],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 2.0, style: .continuous)
                                .stroke(.black.opacity(0.45), lineWidth: 0.7)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 1.6, style: .continuous)
                                .inset(by: 0.7)
                                .stroke(.white.opacity(0.32), lineWidth: 0.55)
                        )
                        .overlay(
                            VStack(spacing: 3.5) {
                                Circle().fill(.black.opacity(0.55)).frame(width: 1.8, height: 1.8)
                                Circle().fill(.black.opacity(0.55)).frame(width: 1.8, height: 1.8)
                            }
                            .offset(y: -2.5)
                        )
                        .frame(width: 11.5, height: 23.5)
                        .position(x: 292, y: 250.5)
                }
                .frame(width: 440, height: 360)
                .rotationEffect(.degrees(33.5), anchor: UnitPoint(x: 294.0 / 440.0, y: 240.0 / 360.0))
            }
            .frame(width: 440, height: 360)
            .shadow(color: .black.opacity(isDark ? 0.62 : 0.44), radius: 4.5, x: 2.5, y: isPlaying ? 3.5 : 5.5)
            .rotationEffect(
                .degrees(isPlaying ? 0 : -23),
                anchor: UnitPoint(x: pivot.x / 440.0, y: pivot.y / 360.0)
            )
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: isPlaying)

            // Satin brushed metal pivot cap sitting above the arm joint
            Circle()
                .fill(
                    LinearGradient(
                        colors: [p.metal[0], p.metal[1], p.metal[2]],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    Circle()
                        .inset(by: 0.6)
                        .stroke(.white.opacity(0.42), lineWidth: 0.85)
                )
                .overlay(
                    Circle()
                        .inset(by: 3.2)
                        .stroke(.black.opacity(0.18), lineWidth: 0.65)
                )
                .frame(width: 28, height: 28)
                .shadow(color: .black.opacity(0.55), radius: 2.8, x: 1.0, y: 1.8)
                .position(pivot)
        }
        .frame(width: 440, height: 360)
    }
}
