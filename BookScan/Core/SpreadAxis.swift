import CoreGraphics
import Foundation

enum QuarterTurn: String, Codable {
  case left, right
}

extension BookLayout {
  // Stored geometry is in reading coordinates. Overlay and gate pixels stay
  // in camera coordinates, including when text direction gets resolved later.
  var cameraFrame: CGRect {
    switch turn {
    case nil: return frame
    case .left:
      return CGRect(x: 1 - frame.maxY, y: frame.minX, width: frame.height, height: frame.width)
    case .right:
      return CGRect(x: frame.minY, y: 1 - frame.maxX, width: frame.height, height: frame.width)
    }
  }

  var cameraLine: Spine? {
    guard let spine else { return nil }
    switch turn {
    case nil: return spine
    case .left: return Spine(top: spine.bottom, bottom: spine.top)
    case .right: return Spine(top: 1 - spine.top, bottom: 1 - spine.bottom)
    }
  }

  func reading(_ direction: QuarterTurn) -> Self {
    guard let turn, turn != direction, let spine else { return self }
    return Self(
      frame: CGRect(x: 1 - frame.maxX, y: 1 - frame.maxY, width: frame.width, height: frame.height),
      spine: Spine(top: 1 - spine.bottom, bottom: 1 - spine.top), manual: manual, turn: direction)
  }
}

enum SpreadAxis {
  static func rotated(_ pixels: [UInt8]) -> [UInt8] {
    let w = PageSignature.width
    let h = PageSignature.height
    guard pixels.count == w * h else { return [] }
    var output = pixels
    for y in 0..<w {
      for x in 0..<h { output[y * h + x] = pixels[x * w + w - 1 - y] }
    }
    return output
  }

  // A raised page can have a sharp light-to-shadow step instead of a dark
  // trough. Require the same polarity across multiple separated bands.
  static func edge(_ pixels: [UInt8], width: Int, frame: CGRect) -> Spine? {
    guard width >= 40, pixels.count % width == 0, pixels.count / width >= 40,
      BookLayout(frame: frame, spine: nil, manual: false).valid
    else { return nil }
    let height = pixels.count / width
    let x0 = Int((frame.minX + 0.24 * frame.width) * Double(width))
    let x1 = Int((frame.minX + 0.76 * frame.width) * Double(width))
    let y0 = Int((frame.minY + 0.08 * frame.height) * Double(height))
    let y1 = Int((frame.maxY - 0.08 * frame.height) * Double(height))
    guard x1 > x0, y1 - y0 >= 20 else { return nil }
    var fits = [(Spine, Double)]()
    for sign in [-1, 1] {
      var peaks = [(Double, Double, Double)]()
      for band in 0..<12 {
        let a = y0 + (y1 - y0) * band / 12
        let b = y0 + (y1 - y0) * (band + 1) / 12
        var best = 0
        var location = 0
        var gradients = [Int]()
        for x in x0...x1 {
          var sum = 0
          for y in a..<b {
            let i = y * width + x
            sum += sign * (Int(pixels[i]) - Int(pixels[i - 1]))
          }
          gradients.append(sum)
          if sum > best {
            best = sum
            location = x
          }
        }
        // Reject repeating text rows and ruled tables.
        if gradients.enumerated().contains(where: {
          abs($0.offset + x0 - location) > 4 && $0.element * 10 >= best * 9
        }) {
          continue
        }
        let strength = Double(best) / Double(b - a)
        if strength >= 13 {
          let t = (Double(a + b) * 0.5 / Double(height) - frame.minY) / frame.height
          peaks.append((t, Double(location), min(65, strength)))
        }
      }
      guard peaks.count >= 7 else { continue }
      for a in peaks {
        for b in peaks where b.0 - a.0 > 0.46 {
          let slope = (b.1 - a.1) / (b.0 - a.0)
          if abs(slope) > Double(width) * frame.width * 0.15 { continue }
          let top = a.1 - slope * a.0
          let support = peaks.filter { abs(top + $0.0 * slope - $0.1) < 1.8 }
          guard support.count >= 7 else { continue }
          let score = support.reduce(0) { $0 + $1.2 - abs(top + $1.0 * slope - $1.1) * 5 }
          let line = Spine(top: top / Double(width), bottom: (top + slope) / Double(width))
          fits.append((line, score))
        }
      }
    }
    guard let best = fits.max(by: { $0.1 < $1.1 }),
      !fits.contains(where: {
        abs($0.0.middle - best.0.middle) > frame.width * 0.07 && $0.1 > best.1 * 0.8
      })
    else { return nil }
    return best.0
  }
}

extension SpreadAxis {
  // A user-requested estimate on an existing, already oriented full image.
  // It suggests a position only. Unlike live detection it cannot trigger capture.
  static func suggestedSeam(_ image: CGImage) throws -> Double? {
    let width = 160
    let height = 120
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
      let data = context.data
    else { throw ScanError("无法分析原图") }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let pixels = Array(
      UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height))
    let frame = CGRect(x: 0, y: 0, width: 1, height: 1)
    let line =
      edge(pixels, width: width, frame: frame)
      ?? SpineDetector.fit(pixels, width: width, frame: frame)
    guard let line, abs(line.top - line.bottom) < 0.06 else { return nil }
    return line.middle
  }
}
