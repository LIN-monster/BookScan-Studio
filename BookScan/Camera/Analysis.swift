import AVFoundation
import CoreImage
import Vision

struct Analysis {
  private static let context = CIContext(options: [.cacheIntermediates: false])
  let layout: BookLayout?
  let preview: CGImage
  private static func readLuma(_ buffer: CVPixelBuffer, width: Int, height: Int) throws -> [UInt8] {
    guard CVPixelBufferGetPlaneCount(buffer) >= 1,
      CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
    else {
      throw ScanError("预览帧不可读")
    }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else {
      throw ScanError("缺少亮度平面")
    }
    return try PageSignature.sample(
      plane: base, width: width, height: height,
      rowBytes: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0))
  }
  static func read(_ buffer: CVPixelBuffer, spread: Bool) throws -> Analysis {
    let w = CVPixelBufferGetWidth(buffer)
    let h = CVPixelBufferGetHeight(buffer)
    let pixels = try readLuma(buffer, width: w, height: h)
    let rect = VNDetectRectanglesRequest()
    rect.minimumAspectRatio = 0.25
    rect.minimumSize = 0.25
    rect.maximumObservations = 5
    let scale = min(1, 720.0 / CGFloat(max(w, h)))
    let reduced = CIImage(cvPixelBuffer: buffer).transformed(
      by: CGAffineTransform(scaleX: scale, y: scale))
    guard let preview = context.createCGImage(reduced, from: reduced.extent) else {
      throw ScanError("预览降采样失败")
    }
    try VNImageRequestHandler(cgImage: preview, orientation: .up).perform([rect])
    let layout = PaperOutline.resolve(
      pixels, vision: rect.results?.map(\.boundingBox) ?? [], spread: spread,
      ratio: CGFloat(w) / CGFloat(h))
    return Analysis(layout: layout, preview: preview)
  }
}
