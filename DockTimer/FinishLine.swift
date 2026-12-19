import AVFoundation
import SwiftUI

/// Where the finish line is in the video picture, as two end points in 0...1 picture coordinates.
struct FinishLine: Codable, Equatable, RawRepresentable {
    var x1 = 0.5, y1 = 0.12, x2 = 0.5, y2 = 0.88

    init() {}

    init?(rawValue: String) {
        let parts = rawValue.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4 else { return nil }
        (x1, y1, x2, y2) = (parts[0], parts[1], parts[2], parts[3])
    }

    var rawValue: String { "\(x1),\(y1),\(x2),\(y2)" }

    var midpoint: CGPoint { CGPoint(x: (x1 + x2) / 2, y: (y1 + y2) / 2) }
}

enum Neon {
    /// Neon pink, bright against water, sky and green pads alike.
    static let line = Color(red: 1, green: 0, blue: 0.486)
}

/// A thin glowing finish line drawn over a video picture, with draggable ends when `editable`.
struct FinishLineOverlay: View {
    @Binding var line: FinishLine
    let videoSize: CGSize
    var editable: Bool

    var body: some View {
        GeometryReader { geo in
            let rect = AVMakeRect(aspectRatio: videoSize, insideRect: CGRect(origin: .zero, size: geo.size))
            let a = place(line.x1, line.y1, in: rect)
            let b = place(line.x2, line.y2, in: rect)
            ZStack {
                Path { path in
                    path.move(to: a)
                    path.addLine(to: b)
                }
                // See-through, with only a faint glow, so a bow crossing the line shows through it.
                .stroke(Neon.line.opacity(0.55), style: StrokeStyle(lineWidth: editable ? 2.5 : 1.5, lineCap: .round))
                .shadow(color: Neon.line.opacity(0.35), radius: 3)
                .shadow(color: Neon.line.opacity(0.2), radius: 8)
                .allowsHitTesting(false)

                if editable {
                    handle(at: a) { point in
                        let p = normalize(point, in: rect)
                        line.x1 = p.x
                        line.y1 = p.y
                    }
                    handle(at: b) { point in
                        let p = normalize(point, in: rect)
                        line.x2 = p.x
                        line.y2 = p.y
                    }
                }
            }
            .coordinateSpace(name: "finishLine")
        }
    }

    private func handle(at point: CGPoint, move: @escaping (CGPoint) -> Void) -> some View {
        Circle()
            .stroke(Neon.line, lineWidth: 3)
            .background(Circle().fill(Color.black.opacity(0.3)))
            .frame(width: 34, height: 34)
            .shadow(color: Neon.line, radius: 4)
            .frame(width: 60, height: 60)
            .contentShape(Circle())
            .position(point)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("finishLine"))
                    .onChanged { move($0.location) }
            )
    }

    private func place(_ x: Double, _ y: Double, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
    }

    private func normalize(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: min(max(0, (point.x - rect.minX) / rect.width), 1),
                y: min(max(0, (point.y - rect.minY) / rect.height), 1))
    }
}

extension View {
    /// Liquid Glass on iOS 26, a tinted see-through panel before that.
    @ViewBuilder
    func liquidBackground(tint: Color, cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            self.glassEffect(.clear.tint(tint.opacity(0.35)).interactive(), in: shape)
        } else {
            self.background(
                shape.fill(tint.opacity(0.28))
                    .overlay(shape.stroke(Color.white.opacity(0.35), lineWidth: 1))
            )
        }
    }
}
