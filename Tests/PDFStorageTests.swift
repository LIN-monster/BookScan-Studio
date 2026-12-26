import CoreText
import PDFKit
import XCTest

@testable import ScanCore

final class PDFStorageTests: XCTestCase {
  // Dense, deterministic RGB raster with paper noise, small English type and colour rules.
  func fixture(width: Int, height: Int) throws -> Data {
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let ptr = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
    for y in 0..<height {
      for x in 0..<width {
        let i = y * ctx.bytesPerRow + 4 * x
        let seed = UInt32(truncatingIfNeeded: (y * width + x) &* 2_654_435_761)
        let v = UInt8(215 + (seed ^ (seed >> 11)) % 36)
        ptr[i] = v
        ptr[i + 1] = v - 3
        ptr[i + 2] = v - 6
        ptr[i + 3] = 255
      }
    }
    let font = CTFontCreateWithName("Helvetica" as CFString, 36, nil)
    let line = CTLineCreateWithAttributedString(
      NSAttributedString(
        string: "Storage test 123", attributes: [.init(kCTFontAttributeName as String): font]))
    ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    for y in stride(from: 60, to: height - 50, by: 76) {
      for x in stride(from: 40, to: width - 280, by: 360) {
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, ctx)
      }
      ctx.setStrokeColor(red: 0.85, green: 0.12, blue: 0.08, alpha: 1)
      ctx.strokeLineSegments(between: [
        CGPoint(x: 25, y: y - 10), CGPoint(x: width - 25, y: y - 10),
      ])
    }
    let data = NSMutableData()
    let dest = try XCTUnwrap(
      CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(
      dest, try XCTUnwrap(ctx.makeImage()),
      [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    return data as Data
  }
  func testHighResolutionPDFStructureAndPhysicalSize() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Dense", rtl: false)
    try await store.create(book)
    let bytes = try fixture(width: 3072, height: 4096)
    for _ in 0..<2 { _ = try await store.save(bytes, book: book, split: nil) }
    let entry = try await store.load()[0]
    let url = try await Exporter.shared.pdf(
      entry, store: store, searchable: false, processing: Processing(), originals: true)
    let pdf = try XCTUnwrap(PDFDocument(url: url))
    XCTAssertEqual(pdf.pageCount, 2)
    for i in 0..<2 {
      let page = try XCTUnwrap(pdf.page(at: i))
      XCTAssertEqual(page.bounds(for: .mediaBox).height, 4096 * 72.0 / 300, accuracy: 0.1)
      XCTAssertEqual(
        PDFStructure.images(try XCTUnwrap(page.pageRef)),
        [.init(width: 3000, height: 4000, filter: "DCTDecode")])
    }
    XCTAssertLessThan(try Data(contentsOf: url, options: .mappedIfSafe).count, 10_000_000)
  }
}

extension PDFStorageTests {
  func testReuseCorruptionAndRecovery() async throws {
    let fm = FileManager.default
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Storage", rtl: false)
    try await store.create(book)
    let shot = try await store.save(syntheticPhoto(), book: book, split: nil)
    let entry = try await store.load()[0]
    let first = try await Exporter.shared.pdf(entry, store: store, searchable: false)
    let backup = try await store.backup(entry)
    let old = root.appending(path: ".export-work.\(UUID()).\(UUID())")
    try fm.createDirectory(at: old, withIntermediateDirectories: false)
    try Data([1]).write(to: old.appending(path: "output.partial"))
    let active = try ExportWork.start(root)
    let reopened = Store(root: root)
    let fresh = try await reopened.load()[0]
    XCTAssertFalse(fm.fileExists(atPath: old.path))
    XCTAssertTrue(fm.fileExists(atPath: active.path))
    try fm.removeItem(at: active)
    let again = try await Exporter.shared.pdf(fresh, store: reopened, searchable: false)
    XCTAssertEqual(first, again)
    let secondBackup = try await reopened.backup(fresh)
    XCTAssertEqual(backup.path, secondBackup.path)
    let changed = try await Exporter.shared.pdf(fresh, store: reopened, searchable: false, dpi: 150)
    XCTAssertNotEqual(first.path, changed.path)
    let receipt = first.deletingPathExtension().appendingPathExtension("json")
    var legacy = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: receipt)) as? [String: Any])
    legacy["key"] = nil
    legacy["digest"] = nil
    try JSONSerialization.data(withJSONObject: legacy).write(to: receipt)
    XCTAssertEqual(exportSummary(first), "图像 PDF · 1 页")
    try Data([0]).write(to: changed)
    let repaired = try await Exporter.shared.pdf(
      fresh, store: reopened, searchable: false, dpi: 150)
    XCTAssertNotEqual(changed.path, repaired.path)
    XCTAssertEqual(PDFDocument(url: repaired)?.pageCount, 1)
    try Data([0]).write(to: store.original(shot))
    for dpi in [150.0, 300.0] {
      do {
        _ = try await Exporter.shared.pdf(fresh, store: reopened, searchable: false, dpi: dpi)
        XCTFail("corrupt input")
      } catch is ScanError {}
    }
    XCTAssertFalse(
      try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".export-work.") })
    XCTAssertTrue(fm.fileExists(atPath: first.path))
  }
}

extension PDFStorageTests {
  func testBatchPreservesCJKFontsAndRejectsTruncation() throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "joined.pdf")
    let output = try PDFBatches(file)
    let image = try XCTUnwrap(
      CGImage(
        jpegDataProviderSource: CGDataProvider(
          data: try fixture(width: 1024, height: 900) as CFData)!, decode: nil,
        shouldInterpolate: true, intent: .defaultIntent))
    for i in 0..<2 {
      let part = dir.appending(path: "\(i).pdf")
      var box = CGRect(x: 0, y: 0, width: 512, height: 450)
      let c = try XCTUnwrap(CGContext(part as CFURL, mediaBox: &box, nil))
      c.beginPage(mediaBox: &box)
      c.draw(image, in: box)
      Line(
        text: "Test \(i) 日本語", rect: CGRect(x: 0.1, y: 0.5, width: 0.5, height: 0.05), confidence: 1
      ).draw(c, size: box.size)
      c.endPage()
      c.closePDF()
      try output.append(part)
    }
    try output.finish(pages: 2)
    let pdf = try XCTUnwrap(PDFDocument(url: file))
    XCTAssertEqual(pdf.pageCount, 2)
    XCTAssertEqual(pdf.findString("日本語").count, 2)
    for i in 0..<2 {
      let page = try XCTUnwrap(pdf.page(at: i))
      XCTAssertTrue(page.string?.contains("Test \(i)") == true)
      XCTAssertEqual(
        PDFStructure.images(try XCTUnwrap(page.pageRef)),
        [.init(width: 1024, height: 900, filter: "DCTDecode")])
    }
    let short = dir.appending(path: "short.pdf")
    try Data(contentsOf: file).dropLast(40).write(to: short)
    let writer = try PDFBatches(dir.appending(path: "rejected.pdf"))
    XCTAssertThrowsError(try writer.append(short))
  }
}

extension PDFStorageTests {
  func testBackupReuseRejectsBadPayloadTrailingDataAndChangedSource() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Backup", rtl: false)
    try await store.create(book)
    let first = try await store.save(fixture(width: 2100, height: 2600), book: book, split: nil)
    _ = try await store.save(syntheticPhoto(), book: book, split: nil)
    let entry = try await store.load()[0]
    let original = try await store.backup(entry)
    var bytes = try Data(contentsOf: original)
    let size = bytes.count
    bytes[bytes.count - 1] ^= 1
    try bytes.write(to: original)
    let replacement = try await store.backup(entry)
    XCTAssertNotEqual(replacement, original)
    XCTAssertEqual(try Data(contentsOf: original), bytes)
    var trailing = try Data(contentsOf: replacement)
    trailing.append(1)
    try trailing.write(to: replacement)
    let valid = try await store.backup(entry)
    XCTAssertNotEqual(valid, replacement)
    XCTAssertEqual(try Data(contentsOf: valid).count, size)
    let again = try await store.backup(entry)
    XCTAssertEqual(again, valid)
    try Data([42]).write(to: store.original(first))
    do {
      _ = try await store.backup(entry)
      XCTFail("未校验原片")
    } catch is ScanError {}
    XCTAssertEqual(try Data(contentsOf: valid).count, size)
    XCTAssertFalse(
      try FileManager.default.contentsOfDirectory(atPath: root.path).contains {
        $0.hasPrefix(".export-work.")
      })
  }
}

extension PDFStorageTests {
  func testPhoneFontDictionaryAndSingleByteGlyphs() {
    let body =
      "<< /Type /Font /Subtype /Type1 /Encoding << /Differences [33 "
      + String(repeating: "/gid12345 ", count: 220) + "] >> /ToUnicode 241 0 R >>"
    XCTAssertEqual(OCRUnicodeMap.reference(in: Data(body.utf8)), 241)
    XCTAssertNil(OCRUnicodeMap.reference(in: Data("<< /Type /Page /ToUnicode 5 0 R >>".utf8)))
    var map = OCRUnicodeMap()
    map.record("防水")
    let table = "begincmap\n2 beginbfrange\n<26><26><2F54>\n<38><39><2f54>\nendbfrange\nendcmap"
    XCTAssertEqual(
      OCRUnicodeMap.corrected(table, using: map.replacements),
      table.replacingOccurrences(of: "<2F54>", with: "<6c34>"))
  }

  func testUnambiguousRadicalMappingOnly() throws {
    let cmap = """
      begincmap
      3 beginbfrange
      <0001><0001><2f54>
      <0002><0002><2f00>
      <0003><0004><2f54>
      endbfrange
      endcmap
      """
    var map = OCRUnicodeMap()
    map.record("防水")
    XCTAssertEqual(
      OCRUnicodeMap.corrected(cmap, using: map.replacements),
      cmap.replacingOccurrences(of: "<0001><0001><2f54>", with: "<0001><0001><6c34>"))
    map.record("\u{2f54}")
    XCTAssertNil(OCRUnicodeMap.corrected(cmap, using: map.replacements))
  }
}
