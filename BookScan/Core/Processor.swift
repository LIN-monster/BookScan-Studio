import CoreImage

enum Profile: String, CaseIterable, Codable {
  case original = "原色"
  case textbook = "高清教材"
  case gray = "灰度"
  case bw = "黑白文档"
  case color = "增强色彩"
}

struct Processing: Codable {
  var profile = Profile.textbook
  var dpi = 300.0
  var version = 1
}

enum Processor {
  static let context = CIContext(options: [.cacheIntermediates: false])
  static func process(_ image: CGImage, options: Processing) throws -> CGImage {
    var input = CIImage(cgImage: image)
    switch options.profile {
    case .original: return image
    case .textbook:
      input = input.applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: 0.18])
    case .gray:
      input = input.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
    case .bw: input = input.applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.45])
    case .color:
      input = input.applyingFilter(
        "CIColorControls", parameters: [kCIInputSaturationKey: 1.1, kCIInputContrastKey: 1.03])
    }
    guard let output = context.createCGImage(input, from: input.extent) else {
      throw ScanError("图像处理失败")
    }
    return output
  }
}
