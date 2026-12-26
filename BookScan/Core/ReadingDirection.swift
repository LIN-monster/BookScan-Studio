import Vision

enum ReadingDirection {
  // Vision can recognize upside-down lines with equal confidence. Their
  // oriented quadrilaterals carry the missing direction information.
  static func infer(_ image: CGImage) throws -> QuarterTurn? {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    let supported = try request.supportedRecognitionLanguages()
    let preferred = supported.filter { ["en", "zh", "ja"].contains(String($0.prefix(2))) }
    guard !preferred.isEmpty else { return nil }
    request.recognitionLanguages = preferred
    try VNImageRequestHandler(cgImage: image, orientation: .left).perform([request])
    var left = 0.0
    var right = 0.0
    for line in request.results ?? [] {
      guard let text = line.topCandidates(1).first else { continue }
      let dx = line.topRight.x - line.topLeft.x
      guard abs(dx) > 2 * abs(line.topRight.y - line.topLeft.y) else { continue }
      let count = text.string.filter { $0.isLetter || $0.isNumber }.count
      guard count >= 3 else { continue }
      let weight = Double(min(count, 30)) * Double(text.confidence)
      if dx > 0 { left += weight } else { right += weight }
    }
    guard max(left, right) >= 6, max(left, right) > min(left, right) * 1.35 else { return nil }
    return left > right ? .left : .right
  }
}
