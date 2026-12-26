import Foundation

/// Secondary evidence for an open book whose curved outer edges are not a
/// single Vision rectangle. Refuse low contrast or clipped outlines.
enum PaperOutline {
  static func detect(_ pixels: [UInt8], spread: Bool, sideways: Bool = false) -> CGRect? {
    let w = sideways ? PageSignature.height : PageSignature.width
    let h = sideways ? PageSignature.width : PageSignature.height
    guard pixels.count == w * h else { return nil }
    var border = [Int](repeating: 0, count: 256)
    var histogram = border
    var n = 0
    for y in 0..<h {
      for x in 0..<w {
        let level = Int(pixels[y * w + x])
        histogram[level] += 1
        if y < 2 || y >= h - 2 || x < 2 || x >= w - 2 {
          border[level] += 1
          n += 1
        }
      }
    }
    func percentile(_ counts: [Int], _ rank: Int) -> Int {
      var sum = 0
      for (i, count) in counts.enumerated() {
        sum += count
        if sum >= rank { return i }
      }
      return 255
    }
    let paper = percentile(histogram, pixels.count * 90 / 100)
    let background = percentile(border, n * 85 / 100)
    guard paper >= 110, paper - background >= 32 else { return nil }
    let threshold = UInt8(background + (paper - background) * 45 / 100)
    var xCounts = [Int](repeating: 0, count: w)
    var yCounts = [Int](repeating: 0, count: h)
    for y in 0..<h {
      for x in 0..<w where pixels[y * w + x] >= threshold {
        xCounts[x] += 1
        yCounts[y] += 1
      }
    }
    func extent(_ projections: [Int], minimum: Int) -> Range<Int>? {
      let cutoff = max(minimum, (projections.max() ?? 0) / 4)
      guard let a = projections.firstIndex(where: { $0 >= cutoff }),
        let b = projections.lastIndex(where: { $0 >= cutoff }),
        a >= 2, b < projections.count - 2, b > a + 1
      else { return nil }
      let span = a..<(b + 1)
      guard projections[span].filter({ $0 >= cutoff }).count * 5 >= 4 * span.count else {
        return nil
      }
      return span
    }
    guard let xs = extent(xCounts, minimum: h / 10), let ys = extent(yCounts, minimum: w / 10),
      xs.count * ys.count > w * h * 16 / 100, xs.count >= (spread ? w / 2 : w / 4),
      ys.count >= h / 5
    else { return nil }
    // Require paper at all four corners, with tolerance for rounded page edges.
    let dx = max(3, xs.count / 7)
    let dy = max(3, ys.count / 7)
    for x0 in [xs.lowerBound, xs.upperBound - dx] {
      for y0 in [ys.lowerBound, ys.upperBound - dy] {
        var count = 0
        for y in y0..<(y0 + dy) {
          for x in x0..<(x0 + dx) where pixels[y * w + x] >= threshold { count += 1 }
        }
        if count * 2 < dx * dy { return nil }
      }
    }
    return CGRect(
      x: Double(xs.lowerBound) / Double(w), y: Double(ys.lowerBound) / Double(h),
      width: Double(xs.count) / Double(w), height: Double(ys.count) / Double(h))
  }

  static func resolve(_ pixels: [UInt8], vision: [CGRect], spread: Bool, ratio: Double = 0.75)
    -> BookLayout?
  {
    guard pixels.count == PageSignature.width * PageSignature.height, ratio > 0 else { return nil }
    let upright = candidate(pixels, vision: vision, spread: spread, sideways: false)
    guard spread else { return upright }
    let rotated = SpreadAxis.rotated(pixels)
    let boxes = vision.map {
      CGRect(x: 1 - $0.maxY, y: $0.minX, width: $0.height, height: $0.width)
    }
    let sideways = candidate(rotated, vision: boxes, spread: true, sideways: true)
    let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    let crossEdge = SpreadAxis.edge(rotated, width: PageSignature.height, frame: full)
    let alongEdge = SpreadAxis.edge(pixels, width: PageSignature.width, frame: full)
    // An apparent "spread" that ends at a strong perpendicular fold can
    // actually be one leaf. Do not cut that leaf into two fragments.
    func plausible(_ layout: BookLayout?, _ aspect: Double, _ perpendicular: Spine?) -> Bool {
      guard let layout, layout.spine != nil else { return false }
      let f = layout.frame
      let shape = f.width * aspect / f.height
      if let perpendicular,
        min(abs(f.minY - perpendicular.middle), abs(f.maxY - perpendicular.middle)) < 0.055
      {
        return false
      }
      return (0.88...2.45).contains(shape)
    }
    let verticalOK = plausible(upright, ratio, crossEdge)
    let horizontalOK = plausible(sideways, 1 / ratio, alongEdge)
    if verticalOK && !horizontalOK { return upright }
    if horizontalOK && !verticalOK { return sideways }
    if verticalOK && horizontalOK, let upright, let sideways {
      let a = upright.frame.width * upright.frame.height
      let b = sideways.frame.width * sideways.frame.height
      if a > b * 1.4 { return upright }
      if b > a * 1.4 { return sideways }
      let v = corroborated(upright, pixels: pixels, width: PageSignature.width)
      let h = corroborated(sideways, pixels: rotated, width: PageSignature.height)
      if v != h { return v ? upright : sideways }
    }
    guard let bounds = (upright ?? sideways)?.cameraFrame else { return nil }
    return BookLayout(frame: bounds, spine: nil, manual: false)
  }

  private static func corroborated(_ layout: BookLayout, pixels: [UInt8], width: Int) -> Bool {
    guard let edge = SpreadAxis.edge(pixels, width: width, frame: layout.frame),
      let trough = SpineDetector.fit(pixels, width: width, frame: layout.frame)
    else { return false }
    return edge.shift(from: trough) < layout.frame.width * 0.05
  }

  private static func candidate(_ pixels: [UInt8], vision: [CGRect], spread: Bool, sideways: Bool)
    -> BookLayout?
  {
    let width = sideways ? PageSignature.height : PageSignature.width
    let rectangle = BookLayout.outerFrame(vision: vision, spread: spread)
    let silhouette = detect(pixels, spread: spread, sideways: sideways)
    var boxes = [rectangle, silhouette].compactMap { $0 }
    if let silhouette, let rectangle, silhouette.contains(rectangle),
      silhouette.width * silhouette.height > rectangle.width * rectangle.height * 1.2
    {
      boxes = [silhouette]
    }
    for bounds in boxes {
      if !spread { return BookLayout(frame: bounds, spine: nil, manual: false) }
      let edge = SpreadAxis.edge(pixels, width: width, frame: bounds)
      let trough = SpineDetector.fit(pixels, width: width, frame: bounds)
      if let edge, let trough, abs(edge.middle - trough.middle) > bounds.width * 0.12 { continue }
      if let line = trough ?? edge {
        let layout = BookLayout(
          frame: bounds, spine: line, manual: false, turn: sideways ? .left : nil)
        if layout.valid { return layout }
      }
    }
    guard let bounds = boxes.first else { return nil }
    let original =
      sideways
      ? CGRect(x: 1 - bounds.maxY, y: bounds.minX, width: bounds.height, height: bounds.width)
      : bounds
    return BookLayout(frame: original, spine: nil, manual: false)
  }
}
