import SwiftUI

/// A paper-cut landscape, scaled to the available width.
struct NightSky: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 360, y: size.height / 148)
            let sky = Gradient(colors: [
                Color(red: 0.06, green: 0.13, blue: 0.23),
                Color(red: 0.10, green: 0.34, blue: 0.40),
                Color(red: 0.50, green: 0.68, blue: 0.62)
            ])
            context.fill(Path(CGRect(x: 0, y: 0, width: 360, height: 148)),
                         with: .linearGradient(sky, startPoint: .zero, endPoint: CGPoint(x: 0, y: 126)))
            let glow = Color(red: 1, green: 0.91, blue: 0.65)
            let ink = Color(red: 0.035, green: 0.115, blue: 0.17)
            for i in 1...53 {
                let x = CGFloat(i * 137 % 360)
                let y = CGFloat(i * i * 17 % 97)
                let r: CGFloat = i.isMultiple(of: 7) ? 2 : 1
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)), with: .color(.white.opacity(0.72)))
            }
            context.drawLayer { layer in
                layer.fill(Path(ellipseIn: CGRect(x: 228, y: 22, width: 42, height: 42)), with: .color(glow))
                layer.blendMode = .destinationOut
                layer.fill(Path(ellipseIn: CGRect(x: 239, y: 14, width: 39, height: 39)), with: .color(.white))
            }
            func shape(_ vertices: [CGPoint]) -> Path {
                var path = Path()
                path.addLines(vertices)
                path.closeSubpath()
                return path
            }
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
            let distant = shape([p(0,95),p(55,70),p(120,104),p(174,78),p(228,106),p(302,72),p(360,91),p(360,148),p(0,148)])
            context.fill(distant, with: .color(Color.cover.opacity(0.72)))
            context.fill(shape([p(0,87),p(92,104),p(166,129),p(262,110),p(360,84),p(360,148),p(0,148)]), with: .color(ink.opacity(0.65)))
            context.fill(shape([p(0,108),p(99,94),p(204,136),p(282,129),p(360,93),p(360,148),p(0,148)]), with: .color(ink))
            for (x,y) in [(CGFloat(68),CGFloat(72)),(98,53),(124,79)] {
                context.fill(shape([p(x-10,116),p(x-10,y),p(x-14,y),p(x,y-24),p(x+14,y),p(x+10,y),p(x+10,116)]), with: .color(ink))
                for dx: CGFloat in [-5, 2] {
                    context.fill(Path(roundedRect: CGRect(x: x+dx, y: y+6, width: 3, height: 8), cornerRadius: 1.5), with: .color(glow))
                }
            }
            for i in 0...10 {
                let x = CGFloat(265+i*10)
                let y = 135 - CGFloat(i*4)
                let h = CGFloat(12 + (i*19 % 23))
                context.fill(shape([p(x-9,y+4),p(x,y-h),p(x+9,y+4)]), with: .color(ink))
            }
        }
        .aspectRatio(360.0 / 148.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .accessibilityHidden(true)
    }
}
