import Foundation

/// Coordinates refer to the upright photo, with (0,0) at the top left.
/// The two x positions meet the top and bottom edges of the frame.
struct Spine: Equatable, Codable {
  var top: Double
  var bottom: Double
  var middle: Double { (top + bottom) / 2 }
  func shift(from other: Self) -> Double {
    max(abs(top - other.top), abs(bottom - other.bottom))
  }
}

struct BookLayout: Equatable, Codable {
  var frame: CGRect
  var spine: Spine?
  var manual: Bool
  var turn: QuarterTurn?

  var valid: Bool {
    guard CGRect(x: 0, y: 0, width: 1, height: 1).contains(frame),
      frame.size.width >= 0.25, frame.size.height >= 0.20
    else { return false }
    guard let spine else { return turn == nil }
    let inset = frame.width * 0.14
    return [spine.top, spine.bottom].allSatisfy {
      $0 >= frame.minX + inset && $0 <= frame.maxX - inset
    }
  }

  // A failed double-page detection must never turn into a silent centre cut
  // or an arbitrary crop of one side. The unmodified image remains available.
  static func forManualShutter(_ detected: Self?, spread: Bool, fresh: Bool) -> Self? {
    guard let detected, detected.valid, detected.manual || fresh,
      spread == (detected.spine != nil)
    else { return nil }
    if detected.manual { return detected }
    guard detected.turn == nil, let spine = detected.spine else { return nil }
    // With no extra turn, the upright photo and guide share a top-left origin.
    // X is normalized to the photo, but the measured endpoints lie at the frame edges.
    let slope = (spine.bottom - spine.top) / detected.frame.height
    let extended = Spine(
      top: spine.top - slope * detected.frame.minY,
      bottom: spine.bottom + slope * (1 - detected.frame.maxY))
    let full = Self(
      frame: CGRect(x: 0, y: 0, width: 1, height: 1), spine: extended, manual: false)
    return full.valid ? full : nil
  }

  func moved(from previous: Self) -> Bool {
    guard turn == previous.turn, (spine == nil) == (previous.spine == nil) else { return true }
    if let spine, let old = previous.spine, spine.shift(from: old) > 0.025 { return true }
    return abs(frame.minX - previous.frame.minX) > 0.025
      || abs(frame.maxX - previous.frame.maxX) > 0.025
      || abs(frame.minY - previous.frame.minY) > 0.025
      || abs(frame.maxY - previous.frame.maxY) > 0.025
  }

  /// Vision boxes are bottom-left based. A spread can be returned as one large
  /// observation or as two separate observations sharing an inner edge.
  static func outerFrame(vision boxes: [CGRect], spread: Bool) -> CGRect? {
    let allowed = CGRect(x: 0.008, y: 0.008, width: 0.984, height: 0.984)
    let visible = boxes.filter { allowed.contains($0) && $0.width * $0.height >= 0.055 }
    var choices = visible
    if spread {
      for left in visible {
        for right in visible where right.minX > left.midX {
          let union = left.union(right)
          let gap = right.minX - left.maxX
          let overlap = min(left.maxY, right.maxY) - max(left.minY, right.minY)
          guard abs(gap) <= union.width * 0.09, overlap > 0.75 * union.height,
            min(left.width, right.width) >= union.width * 0.24
          else { continue }
          choices.append(union)
        }
      }
    }
    guard
      let best = choices.filter({ box in
        box.width * box.height > 0.16 && (!spread || box.width >= 0.48)
      }).max(by: { $0.width * $0.height < $1.width * $1.height })
    else { return nil }
    return CGRect(x: best.minX, y: 1 - best.maxY, width: best.width, height: best.height)
  }
}

enum SpineDetector {
  private struct Point {
    let x: Double
    let y: Double
    let strength: Double
  }

  /// Fit a line to coherent troughs across the book. The search is relative
  /// to the observed book bounds and never defaults to the centre column.
  static func fit(_ pixels: [UInt8], width: Int, frame: CGRect) -> Spine? {
    guard width >= 40, pixels.count % width == 0, pixels.count / width >= 20,
      BookLayout(frame: frame, spine: nil, manual: false).valid
    else { return nil }
    let height = pixels.count / width
    let span = Double(width) * frame.width
    let shoulder = max(3, Int(span / 11))
    let start = Int((frame.minX + frame.width * 0.20) * Double(width))
    let end = Int((frame.maxX - frame.width * 0.20) * Double(width))
    let first = Int((frame.minY + 0.08 * frame.height) * Double(height))
    let last = Int((frame.maxY - 0.08 * frame.height) * Double(height))
    guard start >= shoulder, end + shoulder < width, last - first >= 12 else { return nil }
    var points = [Point]()
    for y in first..<last {
      let offset = y * width
      let t = ((Double(y) + 0.5) / Double(height) - frame.minY) / frame.height
      var x = start
      while x <= end {
        let i = offset + x
        let contrast = Int(min(pixels[i - shoulder], pixels[i + shoulder])) - Int(pixels[i])
        guard contrast >= 15 else {
          x += 1
          continue
        }
        var next = x + 1
        var peak = contrast
        var sum = Double(x * contrast)
        var weight = contrast
        while next <= end {
          let j = offset + next
          let v = Int(min(pixels[j - shoulder], pixels[j + shoulder])) - Int(pixels[j])
          if v < 15 { break }
          peak = max(peak, v)
          sum += Double(next * v)
          weight += v
          next += 1
        }
        points.append(Point(x: sum / Double(weight), y: t, strength: Double(min(peak, 80))))
        x = next
      }
    }
    guard points.count >= (last - first) / 2 else { return nil }

    // Vote in intercept/slope space, then reject a competing, spatially distinct ridge.
    let maxDrift = Int(span * 0.20)
    var peaks = [(x: Int, drift: Int, score: Double)]()
    for drift in -maxDrift...maxDrift {
      var bins = [Double](repeating: 0, count: width)
      for p in points {
        let mid = Int((p.x - (p.y - 0.5) * Double(drift)).rounded())
        if mid > 0 && mid < width - 1 {
          bins[mid] += p.strength
          bins[mid - 1] += p.strength * 0.45
          bins[mid + 1] += p.strength * 0.45
        }
      }
      for x in start...end where bins[x] > 0 && bins[x] >= bins[x - 1] && bins[x] >= bins[x + 1] {
        peaks.append((x, drift, bins[x]))
      }
    }
    guard let best = peaks.max(by: { $0.score < $1.score }),
      !peaks.contains(where: {
        Double(abs($0.x - best.x)) > max(4, span * 0.07) && $0.score >= best.score * 0.82
      })
    else { return nil }

    var support = [Point]()
    for p in points {
      let prediction = Double(best.x) + (p.y - 0.5) * Double(best.drift)
      guard abs(prediction - p.x) <= 1.6 else { continue }
      if let prior = support.last, prior.y == p.y {
        if abs(prior.x - prediction) <= abs(p.x - prediction) { continue }
        support.removeLast()
      }
      support.append(p)
    }
    guard support.count * 100 >= (last - first) * 52, let a = support.first, let b = support.last,
      b.y - a.y > 0.62
    else { return nil }
    let count = Double(support.count)
    let meanX = support.reduce(0) { $0 + $1.x } / count
    let meanY = support.reduce(0) { $0 + $1.y } / count
    var cross = 0.0
    var variance = 0.0
    for p in support {
      cross += (p.x - meanX) * (p.y - meanY)
      variance += (p.y - meanY) * (p.y - meanY)
    }
    let slope = cross / variance
    let top = meanX - meanY * slope
    let line = Spine(top: top / Double(width), bottom: (top + slope) / Double(width))
    guard abs(slope) <= span * 0.22, BookLayout(frame: frame, spine: line, manual: false).valid
    else { return nil }
    return line
  }
}
