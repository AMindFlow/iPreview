import SwiftUI

/// Projects the spine-to-edge arc into narrow textured strips. A moving edge
/// can already show the reverse face while the section near the spine still shows the front.
struct ComicPageCurl: View {
    let front: CGImage
    let back: CGImage
    let start: CGRect
    let end: CGRect
    let startsOnRight: Bool
    let phase: CGFloat

    private struct Point {
        let x: CGFloat
        let top: CGFloat
        let bottom: CGFloat
        let depth: CGFloat
        let angle: CGFloat
    }

    private static let strips = 36

    var body: some View {
        Canvas { context, _ in
            let direction: CGFloat = startsOnRight ? 1 : -1
            let startHinge = startsOnRight ? start.minX : start.maxX
            let endHinge = startsOnRight ? end.maxX : end.minX
            let hinge = interpolate(startHinge, endHinge)
            let width = interpolate(start.width, end.width)
            let height = interpolate(start.height, end.height)
            let midY = interpolate(start.midY, end.midY)
            let lift = sin(.pi * phase)
            let curvature = 1.68 * lift
            let spineAngle = .pi * phase - 0.58 * curvature
            let unit = CGFloat(Self.strips)
            let points = (0...Self.strips).map { sample -> Point in
                let u = CGFloat(sample) / unit
                let angle = spineAngle + curvature * u
                let dx = abs(curvature) < 0.0001 ? u * cos(angle) : (sin(angle) - sin(spineAngle)) / curvature
                let z = abs(curvature) < 0.0001 ? u * sin(angle) : (cos(spineAngle) - cos(angle)) / curvature
                let perspective = 1 / (1 - z * 0.23)
                let center = midY - z * height * 0.028
                let extent = height * perspective / 2
                return Point(x: hinge + direction * width * dx * perspective,
                             top: center - extent, bottom: center + extent, depth: z, angle: angle)
            }
            let crest = points.max { $0.depth < $1.depth }!
            let shadowWidth = width * (0.17 + crest.depth * 0.18)
            let shadow = CGRect(x: crest.x - shadowWidth / 2, y: midY - height * 0.47,
                                width: shadowWidth, height: height * 0.94)
            context.fill(Path(roundedRect: shadow, cornerRadius: min(16, shadowWidth / 5)),
                         with: .linearGradient(Gradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black.opacity(0.28 * lift), location: 0.50),
                            .init(color: .clear, location: 1),
                         ]), startPoint: CGPoint(x: shadow.minX, y: midY),
                         endPoint: CGPoint(x: shadow.maxX, y: midY)))

            let frontImage = context.resolve(Image(decorative: front, scale: 1).resizable())
            let backImage = context.resolve(Image(decorative: back, scale: 1).resizable())
            let depthOrder = (0..<Self.strips).sorted {
                points[$0].depth + points[$0 + 1].depth < points[$1].depth + points[$1 + 1].depth
            }
            for index in depthOrder {
                let a = points[index]
                let b = points[index + 1]
                let showsFront = (b.x - a.x) * direction > 0
                let (left, right) = a.x < b.x ? (a, b) : (b, a)
                let projectedWidth = right.x - left.x
                guard projectedWidth >= 0.08 else { continue }
                let leading = startsOnRight == showsFront ? CGFloat(index) / unit : 1 - CGFloat(index + 1) / unit
                let textureWidth = projectedWidth * unit
                let bleed: CGFloat = 0.4
                func polygon(_ overlap: CGFloat) -> Path {
                    Path { path in
                        path.move(to: CGPoint(x: left.x - overlap, y: left.top))
                        path.addLine(to: CGPoint(x: right.x + overlap, y: right.top))
                        path.addLine(to: CGPoint(x: right.x + overlap, y: right.bottom))
                        path.addLine(to: CGPoint(x: left.x - overlap, y: left.bottom))
                        path.closeSubpath()
                    }
                }
                let outline = polygon(bleed)
                let bitmap = showsFront ? frontImage : backImage
                // Map both halves of the trapezoid independently so printed lines
                // follow the folds without acquiring vertical steps between strips.
                let leftHeight = left.bottom - left.top
                let rightHeight = right.bottom - right.top
                let diagonal = Path { path in
                    path.move(to: CGPoint(x: left.x - bleed, y: left.top - 1))
                    path.addLine(to: CGPoint(x: right.x + bleed, y: right.top - 1))
                    path.addLine(to: CGPoint(x: right.x + bleed, y: right.top + 0.45))
                    path.addLine(to: CGPoint(x: left.x - bleed, y: left.bottom + 0.45))
                    path.closeSubpath()
                }
                let opposite = Path { path in
                    path.move(to: CGPoint(x: left.x - bleed, y: left.bottom - 0.45))
                    path.addLine(to: CGPoint(x: right.x + bleed, y: right.top - 0.45))
                    path.addLine(to: CGPoint(x: right.x + bleed, y: right.bottom + 1))
                    path.addLine(to: CGPoint(x: left.x - bleed, y: left.bottom + 1))
                    path.closeSubpath()
                }
                let sourceRect = CGRect(x: -leading * textureWidth, y: 0, width: textureWidth, height: 1)
                var topHalf = context
                topHalf.clip(to: outline)
                topHalf.clip(to: diagonal)
                topHalf.concatenate(CGAffineTransform(a: 1, b: (right.top - left.top) / projectedWidth,
                                                      c: 0, d: leftHeight, tx: left.x, ty: left.top))
                topHalf.draw(bitmap, in: sourceRect)
                var bottomHalf = context
                bottomHalf.clip(to: outline)
                bottomHalf.clip(to: opposite)
                bottomHalf.concatenate(CGAffineTransform(a: 1, b: (right.bottom - left.bottom) / projectedWidth,
                                                         c: 0, d: rightHeight, tx: left.x, ty: left.bottom - rightHeight))
                bottomHalf.draw(bitmap, in: sourceRect)
                let normal = abs(cos((a.angle + b.angle) / 2))
                let shade = (1 - normal) * lift * (showsFront ? 0.23 : 0.16)
                let lightingArea = polygon(0)
                context.fill(lightingArea, with: .color(.black.opacity(shade)))
                let sheen = lift * 0.12 * pow(max(0, 1 - abs(normal - 0.42) / 0.32), 2)
                context.fill(lightingArea, with: .color(.white.opacity(sheen)))
            }
        }
        .accessibilityHidden(true)
    }

    private func interpolate(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * phase }
}
