import SwiftUI

struct FoundationMark: View {
  var body: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      let height = geometry.size.height
      ZStack {
        Ellipse().fill(Color.foundationAccent.opacity(0.20))
          .frame(width: width * 0.62, height: height * 0.12).offset(y: height * 0.34)
        Path { path in
          path.move(to: CGPoint(x: width * 0.5, y: height * 0.06))
          path.addLine(to: CGPoint(x: width * 0.90, y: height * 0.39))
          path.addLine(to: CGPoint(x: width * 0.5, y: height * 0.79))
          path.addLine(to: CGPoint(x: width * 0.10, y: height * 0.39))
          path.closeSubpath()
        }.fill(Color.foundationAccent)
        Path { path in
          path.move(to: CGPoint(x: width * 0.5, y: height * 0.06))
          path.addLine(to: CGPoint(x: width * 0.90, y: height * 0.39))
          path.addLine(to: CGPoint(x: width * 0.5, y: height * 0.46))
          path.addLine(to: CGPoint(x: width * 0.10, y: height * 0.39))
          path.closeSubpath()
        }.fill(.white.opacity(0.40))
      }
    }.accessibilityLabel("Foundation floating diamond")
  }
}
