import SwiftUI

struct FrameGuide: View {
  @Binding var options: Options
  let live: BookLayout?
  let editing: Bool

  var body: some View {
    let turn = options.fixed ? (options.spread ? options.manualTurn : nil) : live?.turn
    GeometryReader { proxy in
      let size = proxy.size
      guide.frame(
        width: turn == nil ? size.width : size.height,
        height: turn == nil ? size.height : size.width
      )
      .rotationEffect(.degrees(turn == nil ? 0 : turn == .left ? 90 : -90))
      .position(x: size.width / 2, y: size.height / 2)
    }
  }
  private var guide: some View {
    GeometryReader { proxy in
      let size = proxy.size
      let bounds = options.fixed ? options.fixedLayout.frame : live?.frame
      let line = options.fixed ? options.line : live?.spine
      if let b = bounds {
        let r = b.applying(CGAffineTransform(scaleX: size.width, y: size.height))
        Rectangle().stroke(.mint, lineWidth: 2).frame(width: r.width, height: r.height)
          .position(x: r.midX, y: r.midY)
        if options.spread, let line {
          Path { p in
            p.move(to: CGPoint(x: line.top * size.width, y: r.minY))
            p.addLine(to: CGPoint(x: line.bottom * size.width, y: r.maxY))
          }.stroke(.yellow, lineWidth: 2)
          if editing {
            handle("书脊上端", .yellow, line.top * size.width, r.minY) { p in
              options.line.top = clamp(p.x / size.width, to: b)
            }
            handle("书脊下端", .yellow, line.bottom * size.width, r.maxY) { p in
              options.line.bottom = clamp(p.x / size.width, to: b)
            }
          }
        }
        if editing {
          handle("左上角", .mint, r.minX, r.minY) { p in
            resize(
              CGRect(
                x: min(max(0, p.x / size.width), b.maxX - 0.26),
                y: min(max(0, p.y / size.height), b.maxY - 0.21),
                width: b.maxX - min(max(0, p.x / size.width), b.maxX - 0.26),
                height: b.maxY - min(max(0, p.y / size.height), b.maxY - 0.21)))
          }
          handle("右下角", .mint, r.maxX, r.maxY) { p in
            resize(
              CGRect(
                x: b.minX, y: b.minY, width: max(0.26, min(1, p.x / size.width) - b.minX),
                height: max(0.21, min(1, p.y / size.height) - b.minY)))
          }
        }
      }
    }.coordinateSpace(name: "guide").allowsHitTesting(editing)
  }
  private func clamp(_ x: Double, to frame: CGRect) -> Double {
    min(frame.maxX - frame.width * 0.15, max(frame.minX + frame.width * 0.15, x))
  }
  private func resize(_ rect: CGRect) {
    options.manualFrame = rect
    options.line = Spine(
      top: clamp(options.line.top, to: rect), bottom: clamp(options.line.bottom, to: rect))
  }
  private func handle(
    _ name: String, _ color: Color, _ x: CGFloat, _ y: CGFloat, _ moved: @escaping (CGPoint) -> Void
  ) -> some View {
    Circle().fill(color).overlay(Circle().stroke(.black, lineWidth: 2))
      .frame(width: 20, height: 20).frame(width: 44, height: 44).contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .named("guide")).onChanged {
          moved($0.location)
        }
      )
      .accessibilityLabel(name).position(x: x, y: y)
  }
}
