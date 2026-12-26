import Accelerate
import Foundation

/// Small, fixed-size luma raster. Only the last committed frame needs to be resident.
struct PageSignature: Equatable {
  static let width = 120
  static let height = 160
  let data: Data

  init?(_ data: Data) {
    guard data.count == Self.width * Self.height else { return nil }
    self.data = data
  }

  static func sample(plane: UnsafeMutableRawPointer, width: Int, height: Int, rowBytes: Int) throws
    -> [UInt8]
  {
    guard width > 0, height > 0, rowBytes >= width else { throw ScanError("预览亮度平面尺寸错误") }
    var source = vImage_Buffer(
      data: plane, height: vImagePixelCount(height), width: vImagePixelCount(width),
      rowBytes: rowBytes)
    var result = [UInt8](repeating: 0, count: Self.width * Self.height)
    let status = result.withUnsafeMutableBytes { destination in
      var target = vImage_Buffer(
        data: destination.baseAddress, height: vImagePixelCount(Self.height),
        width: vImagePixelCount(Self.width), rowBytes: Self.width)
      return vImageScale_Planar8(&source, &target, nil, vImage_Flags(kvImageNoFlags))
    }
    guard status == kvImageNoError else { throw ScanError("预览缩放失败") }
    return result
  }

  // Local contrast relative to the brighter of the centre and its neighbours.
  // Smooth gradients have little response. Scaling by local light limits exposure drift.
  struct Contrast {
    let absolute: Int16
    let relative: Int16
    func differs(from other: Contrast) -> Bool {
      // Subtracting smooth shadow preserves the former, changing gain preserves the latter.
      abs(absolute - other.absolute) > 18 && abs(relative - other.relative) > 22
    }
  }
  static func detail(_ pixels: [UInt8]) -> [Contrast] {
    let w = width
    guard pixels.count == w * height else { return [] }
    var detail = [Contrast](repeating: Contrast(absolute: 0, relative: 0), count: pixels.count)
    for i in w..<(pixels.count - w) {
      let neighbors =
        Int(pixels[i - w]) + Int(pixels[i + w]) + Int(pixels[i - 1]) + Int(pixels[i + 1])
      let center = 4 * Int(pixels[i])
      detail[i] = Contrast(
        absolute: Int16((neighbors - center) / 4),
        relative: Int16((neighbors - center) * 200 / max(320, neighbors, center)))
    }
    return detail
  }

  /// Reject a nearly identical frame even when the stand moved by a few samples.
  /// Search only after the candidate is stable. Abort each comparison once enough
  /// independent rows and significant differences have been observed.
  static func changed(_ lhs: [Contrast], _ rhs: [Contrast], sensitivity: Double, recentTurn: Bool)
    -> Bool
  {
    let w = width
    guard lhs.count == w * height, rhs.count == lhs.count else { return false }
    let required = Int((recentTurn ? 0.006 : 0.012) * Double(lhs.count) * sensitivity / 9)
    for dy in [0, -1, 1, -2, 2] {
      for dx in [0, -1, 1, -2, 2] {
        let offset = dy * w + dx
        var count = 0
        var rows = 0
        for y in 5..<(height - 5) {
          let before = count
          for i in (y * w + 5)..<(y * w + w - 5) {
            if lhs[i].differs(from: rhs[i + offset]) { count += 1 }
          }
          if count - before >= 3 { rows += 1 }
          if count >= required && rows >= 5 { break }
        }
        if count < required || rows < 5 { return false }
      }
    }
    return true
  }
}
