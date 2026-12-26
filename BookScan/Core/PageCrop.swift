import CoreGraphics
import Foundation

extension BookLayout {
  /// Preserve a border around automated detections. Manual frames are exact.
  var region: CGRect {
    manual
      ? frame
      : frame.insetBy(dx: -0.025, dy: -0.025).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
  }

  func crop(_ image: CGImage, right: Bool) throws -> CGImage {
    guard valid else { throw ScanError("无效的书页范围") }
    let w = CGFloat(image.width)
    let h = CGFloat(image.height)
    let x0 = (region.minX * w).rounded()
    let x1 = (region.maxX * w).rounded()
    let y0 = (region.minY * h).rounded()
    let y1 = (region.maxY * h).rounded()
    var left = x0
    var end = x1
    var top = x0
    var bottom = x0
    if let spine {
      let slope = (spine.bottom - spine.top) / frame.height
      top = ((spine.top + (region.minY - frame.minY) * slope) * w).rounded()
      bottom = ((spine.bottom + (region.maxY - frame.maxY) * slope) * w).rounded()
      guard min(top, bottom) > x0, max(top, bottom) < x1 else { throw ScanError("书脊超出页面范围") }
      if right { left = min(top, bottom) } else { end = max(top, bottom) }
    }
    let rect = CGRect(x: left, y: y0, width: end - left, height: y1 - y0)
    guard !rect.isEmpty, let cut = image.cropping(to: rect) else { throw ScanError("页面裁剪失败") }
    guard top != bottom else { return cut }
    // Draw without scaling; mask only the neighbouring page beyond the seam.
    guard
      let ctx = CGContext(
        data: nil, width: cut.width, height: cut.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw ScanError("页面分割内存不足") }
    let size = CGRect(origin: .zero, size: rect.size)
    ctx.interpolationQuality = .none
    ctx.draw(cut, in: size)
    let outside = right ? 0.0 : size.width
    ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    ctx.move(to: CGPoint(x: top - left, y: size.height))
    ctx.addLine(to: CGPoint(x: bottom - left, y: 0))
    ctx.addLine(to: CGPoint(x: outside, y: 0))
    ctx.addLine(to: CGPoint(x: outside, y: size.height))
    ctx.closePath()
    ctx.fillPath()
    guard let result = ctx.makeImage() else { throw ScanError("无法生成分割结果") }
    return result
  }
}
