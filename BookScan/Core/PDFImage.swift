import CoreGraphics
import Foundation
import ImageIO

/// Keep PDF geometry in source pixels. The raster budget is independent of nominal DPI.
struct PDFImage {
  let raster: CGImage
  let scale: Double
  let quality: Double

  static func render(
    _ url: URL, shot: Shot, page: Page?, correction: SpreadCorrection?, options: Processing
  ) throws -> PDFImage {
    let data = try Store.checked(url, shot)
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
      let meta = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
      let w = meta[kCGImagePropertyPixelWidth] as? Int,
      let h = meta[kCGImagePropertyPixelHeight] as? Int,
      min(w, h) > 0
    else { throw ScanError("原图尺寸不可用") }
    let full = max(w, h)
    let split = page != nil && shot.isSpread && (shot.pendingSide == nil || correction != nil)
    let frame = shot.layout?.frame ?? CGRect(x: 0, y: 0, width: 1, height: 1)
    let tight = page != nil && frame.width * frame.height < 0.58
    // A crop needs more source pixels than its final page. Preserve extra
    // detail on narrow leaves and high-contrast line art.
    let fine = options.profile == .bw || tight
    let budget = split || fine ? 5000 : (page == nil || shot.isSpread || full >= 6000 ? 4000 : 3500)
    let image = try Imaging.decode(
      src, shot: shot, page: page, limit: min(full, budget), correction: correction)
    let raster = try Processor.process(image, options: options)
    return PDFImage(
      raster: raster, scale: max(1, Double(full) / Double(budget)),
      quality: fine || split ? 0.90 : 0.85)
  }

  func embedded() throws -> CGImage {
    // Keep tiny graphics lossless. Do not use ImageIO thumbnail decoding
    // on the JPEG: Quartz would receive pixels and Flate-encode them again.
    if max(raster.width, raster.height) <= 800 { return raster }
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)
    else { throw ScanError("无法创建 JPEG 编码器") }
    CGImageDestinationAddImage(
      dest, raster, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    guard CGImageDestinationFinalize(dest),
      let provider = CGDataProvider(data: data as CFData),
      let encoded = CGImage(
        jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true,
        intent: .defaultIntent),
      encoded.width == raster.width, encoded.height == raster.height
    else { throw ScanError("PDF 图像编码失败") }
    return encoded
  }
}
