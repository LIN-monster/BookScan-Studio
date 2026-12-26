import CoreImage
import CoreText
import CryptoKit
import PDFKit
import Vision

enum Imaging {
  static func render(
    _ url: URL, shot: Shot, page: Page?, limit: Int = 16000, correction: SpreadCorrection? = nil
  ) throws -> CGImage {
    let data = try Store.checked(url, shot)
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
      throw ScanError("无法读取原图")
    }
    return try decode(source, shot: shot, page: page, limit: limit, correction: correction)
  }
  static func decode(
    _ source: CGImageSource, shot: Shot, page: Page?, limit: Int, correction: SpreadCorrection?
  ) throws -> CGImage {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: limit,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw ScanError("无法读取原图") }
    if let correction, shot.isSpread {
      guard correction.valid else { throw ScanError("书脊位置无效") }
      let orientation: CGImagePropertyOrientation
      switch correction.rotation {
      case .left: orientation = .left
      case .right: orientation = .right
      case .down: orientation = .down
      case .up: orientation = .up
      }
      let rotated = CIImage(cgImage: image).oriented(orientation)
      var rect = rotated.extent
      if let page {
        let x = (rect.width * correction.seam).rounded()
        if page.start > 0 {
          rect.origin.x += x
          rect.size.width -= x
        } else {
          rect.size.width = x
        }
      }
      guard !rect.isEmpty, let output = Processor.context.createCGImage(rotated, from: rect) else {
        throw ScanError("旋转分割失败")
      }
      return output
    }
    if let layout = shot.layout, let turn = layout.turn {
      let rotated = CIImage(cgImage: image).oriented(turn == .left ? .left : .right)
      guard let upright = Processor.context.createCGImage(rotated, from: rotated.extent) else {
        throw ScanError("双页旋转失败")
      }
      guard let page else { return upright }
      return try layout.crop(upright, right: page.start > 0)
    }
    guard let page else { return image }
    if let layout = shot.layout { return try layout.crop(image, right: page.start > 0) }
    let left = (Double(image.width) * page.start).rounded()
    let right = (Double(image.width) * page.end).rounded()
    guard
      let crop = image.cropping(
        to: CGRect(x: left, y: 0, width: right - left, height: Double(image.height)))
    else { throw ScanError("分割失败") }
    return crop
  }
}

struct Line: Codable {
  let text: String
  let rect: CGRect
  let confidence: Float
  var quarterTurns: Int = 0
  static func recognize(_ image: CGImage) throws -> [Line] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    let supported = try request.supportedRecognitionLanguages()
    let required = ["ja", "zh-Hans", "en"]
    let languages = required.compactMap { prefix in supported.first { $0.hasPrefix(prefix) } }
    guard languages.count == required.count else {
      throw ScanError("设备未完整提供日文、简体中文与英文 OCR，请选择普通 PDF")
    }
    request.recognitionLanguages = languages
    request.automaticallyDetectsLanguage = true
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).compactMap {
      guard let candidate = $0.topCandidates(1).first else { return nil }
      let dx = ($0.topRight.x - $0.topLeft.x) * CGFloat(image.width)
      let dy = ($0.topRight.y - $0.topLeft.y) * CGFloat(image.height)
      let rotation = abs(dy) > abs(dx) ? (dy > 0 ? 1 : -1) : (dx < 0 ? 2 : 0)
      return Line(
        text: candidate.string, rect: $0.boundingBox, confidence: candidate.confidence,
        quarterTurns: rotation)
    }
  }
  func draw(_ context: CGContext, size: CGSize) {
    let bounds = rect.applying(CGAffineTransform(scaleX: size.width, y: size.height))
    let sideways = abs(quarterTurns) == 1
    let box = CGRect(
      x: 0, y: 0, width: sideways ? bounds.height : bounds.width,
      height: sideways ? bounds.width : bounds.height)
    let font = CTFontCreateWithName("Helvetica" as CFString, box.height, nil)
    let attributed = NSAttributedString(
      string: text, attributes: [.init(kCTFontAttributeName as String): font])
    let line = CTLineCreateWithAttributedString(attributed)
    var descent: CGFloat = 0
    var ascent: CGFloat = 0
    let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
    guard width > 0, ascent + descent > 0 else { return }
    context.saveGState()
    context.translateBy(x: bounds.midX, y: bounds.midY)
    context.rotate(by: CGFloat(quarterTurns) * CGFloat.pi / 2)
    context.translateBy(x: -box.midX, y: -box.midY)
    context.scaleBy(x: box.width / width, y: box.height / (ascent + descent))
    context.textMatrix = .identity
    context.textPosition = CGPoint(x: 0, y: descent)
    context.setTextDrawingMode(.invisible)
    CTLineDraw(line, context)
    context.restoreGState()
  }
}

extension LibraryEntry {
  func outputPages(originals: Bool) -> [(Shot, Page?)] {
    shots.flatMap { shot -> [(Shot, Page?)] in
      if originals { return [(shot, nil)] }
      return pages(shot).map { (shot, $0) }
    }
  }
}

struct OCRFailure: LocalizedError {
  let pages: [Int]
  let canKeep: Bool
  var errorDescription: String? {
    pages.isEmpty
      ? "未识别到文字，可改用普通 PDF" : "第 \(pages.map(String.init).joined(separator: "、")) 页识别失败，原图仍保留"
  }
}

actor Exporter {
  private var active = Set<UUID>()
  private let recognize: (CGImage) throws -> [Line]
  init(recognize: @escaping (CGImage) throws -> [Line] = Line.recognize) {
    self.recognize = recognize
  }
  static let shared = Exporter()
  func pdf(
    _ entry: LibraryEntry, store: Store, searchable: Bool, dpi: Double = 300,
    processing: Processing = Processing(profile: .original), originals: Bool = false,
    acceptingFailures: [Int] = [], progress: @Sendable (String) -> Void = { _ in }
  ) async throws -> URL {
    guard active.insert(entry.id).inserted else { throw ScanError("本书正在导出") }
    defer { active.remove(entry.id) }
    progress("正在核对照片")
    let jobs = entry.outputPages(originals: originals)
    try await store.validate(entry)
    guard entry.count > 0, dpi > 0 else { throw ScanError("无可导出页面或 DPI 无效") }
    let folder = store.folder(entry.id).appending(path: "Exports")
    let url = folder.appending(path: UUID().uuidString)
    try Task.checkCancellation()
    var config = processing
    config.dpi = dpi
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let key = Data(
      SHA256.hash(
        data: try encoder.encode(
          PDFInput(
            encodingVersion: searchable ? 5 : 4, input: entry.shots,
            correction: entry.book.correction, originals: originals,
            options: config, searchable: searchable))))
    for candidate in try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil)
    where candidate.pathExtension == "pdf"
      && UUID(uuidString: candidate.deletingPathExtension().lastPathComponent) != nil
    {
      try Task.checkCancellation()
      let side = candidate.deletingPathExtension().appendingPathExtension("json")
      guard let data = try? Data(contentsOf: side, options: .mappedIfSafe),
        let old = try? JSONDecoder().decode(Receipt.self, from: data),
        old.output == candidate.lastPathComponent, old.verifiedPages == jobs.count,
        !searchable || ((old.textPages ?? 0) > 0 && old.failedPages == []),
        old.key == key, let hash = old.digest, (try? ExportWork.digest(candidate)) == hash
      else { continue }
      for shot in entry.shots {
        guard try ExportWork.digest(store.original(shot)) == shot.digest else {
          throw ScanError("第 \(shot.number) 拍原图校验失败")
        }
      }
      try Task.checkCancellation()
      try await store.validate(entry)
      return folder.appending(path: candidate.lastPathComponent)
    }
    let work = try ExportWork.start(store.root)
    defer { try? FileManager.default.removeItem(at: work) }
    let temp = work.appending(path: "output.partial")
    var sizes = [CGSize]()
    var expected = [PDFStructure.Image?]()
    var probes = [[String]]()
    var empty = [Int]()
    var failed = [Int]()
    var sampleBytes = 0
    let samples = entry.shots.prefix(3)
    for shot in samples {
      sampleBytes += try store.original(shot).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    }
    try ExportWork.space(work, needed: sampleBytes / max(samples.count, 1) * entry.shots.count)
    var batches = jobs.count > PDFBatches.limit ? try PDFBatches(temp) : nil
    for start in stride(from: 0, to: jobs.count, by: PDFBatches.limit) {
      try autoreleasepool {
        let part = searchable || batches != nil ? work.appending(path: "segment.pdf") : temp
        defer { if batches != nil { try? FileManager.default.removeItem(at: part) } }
        guard let context = CGContext(part as CFURL, mediaBox: nil, nil) else {
          throw ScanError("无法创建 PDF")
        }
        var unicode = OCRUnicodeMap()
        var closed = false
        defer { if !closed { context.closePDF() } }
        for (shot, page) in jobs.dropFirst(start).prefix(PDFBatches.limit) {
          try Task.checkCancellation()
          try autoreleasepool {
            try ExportWork.space(work)
            let image = try PDFImage.render(
              store.original(shot), shot: shot, page: page, correction: entry.book.correction,
              options: config)
            var box = CGRect(
              x: 0, y: 0, width: Double(image.raster.width) * image.scale * 72 / dpi,
              height: Double(image.raster.height) * image.scale * 72 / dpi)
            try Task.checkCancellation()
            let number = sizes.count + 1
            var lines = [Line]()
            if searchable {
              progress("正在识别第 \(number) / \(jobs.count) 页")
              do {
                lines = try recognize(image.raster).filter { !$0.text.isEmpty }
                if lines.isEmpty { empty.append(number) }
              } catch is CancellationError { throw CancellationError() } catch let error
                as ScanError
              { throw error } catch { failed.append(number) }
            }
            progress("正在写入第 \(number) / \(jobs.count) 页")
            try Task.checkCancellation()
            let embedded = try image.embedded()
            expected.append(
              max(embedded.width, embedded.height) > 800
                ? .init(width: embedded.width, height: embedded.height, filter: "DCTDecode") : nil)
            sizes.append(box.size)
            probes.append([lines.first?.text, lines.last?.text].compactMap { $0 })
            context.beginPage(mediaBox: &box)
            context.draw(embedded, in: box)
            for line in lines {
              unicode.record(line.text)
              line.draw(context, size: box.size)
            }
            context.endPage()
          }
        }
        context.closePDF()
        closed = true
        let replacements = searchable ? unicode.replacements : [:]
        if searchable && batches == nil {
          // Keep the direct Quartz result for short documents that need no mapping repair.
          if replacements.isEmpty {
            try FileManager.default.moveItem(at: part, to: temp)
            return
          }
          batches = try PDFBatches(temp)
        }
        if batches != nil {
          let length = try part.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
          let remaining = jobs.count - sizes.count
          try ExportWork.space(work, needed: length + remaining * (length / (sizes.count - start)))
        }
        try batches?.append(part, replacements: replacements)
      }
    }
    let hits = probes.filter { !$0.isEmpty }.count
    if searchable && (hits == 0 || (!failed.isEmpty && failed != acceptingFailures)) {
      throw OCRFailure(pages: failed, canKeep: hits > 0)
    }
    try batches?.finish(pages: jobs.count)
    try Task.checkCancellation()
    guard let pdf = PDFDocument(url: temp),
      pdf.pageCount == jobs.count
    else {
      throw ScanError("PDF 页数异常")
    }
    for i in sizes.indices {
      try Task.checkCancellation()
      try autoreleasepool {
        progress("正在校验第 \(i+1) / \(jobs.count) 页")
        guard let page = pdf.page(at: i),
          abs(page.bounds(for: .mediaBox).width - sizes[i].width) < 1,
          abs(page.bounds(for: .mediaBox).height - sizes[i].height) < 1
        else { throw ScanError("PDF 尺寸异常") }
        if let check = expected[i] {
          guard let ref = page.pageRef, PDFStructure.images(ref) == [check] else {
            throw ScanError("第 \(i+1) 页没有保留 JPEG 编码，已中止导出")
          }
        }
        if !probes[i].allSatisfy({ page.string?.contains($0) == true }) {
          throw ScanError("第 \(i+1) 页文字层验证失败，可导出图像 PDF")
        }
      }
    }
    try ExportWork.space(work)
    let final = url.appendingPathExtension("pdf")
    let record = Receipt(
      input: entry.shots, correction: entry.book.correction, originals: originals, options: config,
      searchable: searchable, output: final.lastPathComponent,
      date: Date(), key: key, digest: try ExportWork.digest(temp),
      verifiedPages: jobs.count, textPages: hits, emptyPages: empty, failedPages: failed)
    try await store.publish(entry, temp: temp, final: final, receipt: encoder.encode(record))
    return final
  }
}

private struct PDFInput: Encodable {
  let encodingVersion: Int
  let input: [Shot]
  let correction: SpreadCorrection?
  let originals: Bool
  let options: Processing
  let searchable: Bool
}

struct Receipt: Codable {
  let input: [Shot]
  var correction: SpreadCorrection?
  var originals: Bool?
  let options: Processing
  let searchable: Bool
  let output: String
  let date: Date
  var key: Data?
  var digest: Data?
  var verifiedPages: Int?
  var textPages: Int?
  var emptyPages: [Int]?
  var failedPages: [Int]?
}

func readReceipt(_ url: URL) -> Receipt? {
  guard url.pathExtension == "pdf" else { return nil }
  let sidecar = url.deletingPathExtension().appendingPathExtension("json")
  guard let data = try? Data(contentsOf: sidecar, options: .mappedIfSafe),
    let record = try? JSONDecoder().decode(Receipt.self, from: data),
    record.output == url.lastPathComponent
  else { return nil }
  return record
}

func exportSummary(_ url: URL) -> String? {
  guard let record = readReceipt(url) else { return nil }
  let count =
    record.originals == true
    ? record.input.count : record.input.reduce(0) { $0 + $1.renderedPages(record.correction).count }
  if !record.searchable { return "图像 PDF · \(count) 页" }
  guard record.verifiedPages == count, let hits = record.textPages else {
    return "OCR 未验证 · \(count) 页"
  }
  if hits == 0 { return "未识别到文字 · \(count) 页" }
  if let failed = record.failedPages, !failed.isEmpty {
    return "部分页面不可搜索 · \(count) 页 · 失败页 \(failed.map(String.init).joined(separator: "、"))"
  }
  return "可搜索 PDF · \(count) 页"
}
