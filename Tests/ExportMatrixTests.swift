import CoreText
import PDFKit
import XCTest

@testable import ScanCore

final class ExportMatrixTests: XCTestCase {
  static func chart(_ number: Int) throws -> Data {
    let c = try XCTUnwrap(
      CGContext(
        data: nil, width: 1600, height: 900, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
    c.setFillColor(gray: 0, alpha: 1)
    c.addLines(between: [
      CGPoint(x: 8, y: 8), CGPoint(x: 1592, y: 8), CGPoint(x: 1430, y: 890),
      CGPoint(x: 170, y: 890), CGPoint(x: 8, y: 8),
    ])
    c.strokePath()
    for x in [0, 1576] { for y in [0, 876] { c.fill(CGRect(x: x, y: y, width: 24, height: 24)) } }
    for (i, label) in [
      "BookScan Test", "対称性", "線形代数学", "矩阵运算", "LEFT \(number)", "RIGHT \(number)",
    ].enumerated() {
      c.textPosition = CGPoint(x: i == 5 ? 1010 : 210, y: 740 - min(i, 4) * 145)
      let font = CTFontCreateWithName(
        (i == 3 ? "PingFangSC-Regular" : "HiraginoSans-W4") as CFString, 72, nil)
      CTLineDraw(
        CTLineCreateWithAttributedString(
          NSAttributedString(
            string: label, attributes: [.init(kCTFontAttributeName as String): font])), c)
    }
    let out = NSMutableData()
    let dest = try XCTUnwrap(
      CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(dest, try XCTUnwrap(c.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    return out as Data
  }
  func testBoundaries() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Matrix", rtl: false)
    try await store.create(book)
    let extended = ProcessInfo.processInfo.environment["BOOKSCAN_MATRIX"]
    for i in 1...(extended == nil ? 17 : 50) {
      let bytes = try autoreleasepool { try Self.chart(i) }
      _ = try await store.save(bytes, book: book, split: nil)
      guard (extended == nil ? [1, 16, 17] : [1, 10, 15, 16, 17, 31, 32, 33, 50]).contains(i) else {
        continue
      }
      let entry = try await store.load()[0]
      for search in [false, true] {
        let url = try await Exporter.shared.pdf(
          entry, store: store, searchable: search, originals: true)
        let doc = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(doc.pageCount, i)
        if let extended {
          try FileManager.default.copyItem(
            at: url, to: URL(fileURLWithPath: extended).appending(path: "\(i)-\(search).pdf"))
        }
        for j in 0..<i {
          let page = try XCTUnwrap(doc.page(at: j))
          if search {
            XCTAssertTrue(page.string?.contains("BookScan Test") == true)
          } else {
            XCTAssertEqual(page.numberOfCharacters, 0)
          }
        }
      }
    }
  }
}

extension ExportMatrixTests {
  func testPartialConsentAndNoText() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Fault", rtl: false)
    try await store.create(book)
    _ = try await store.save(Self.chart(1), book: book, split: nil)
    _ = try await store.save(syntheticPhoto(), book: book, split: nil)
    let entry = try await store.load()[0]
    let plain = try await Exporter.shared.pdf(entry, store: store, searchable: false)
    let expected = try Data(contentsOf: plain)
    let partial = Exporter { image in
      if image.width == 400 { throw CocoaError(.fileReadUnknown) }
      return try Line.recognize(image)
    }
    for engine in [
      partial, Exporter { _ in [] }, Exporter { _ in throw CocoaError(.fileReadUnknown) },
    ] {
      do {
        _ = try await engine.pdf(entry, store: store, searchable: true)
        XCTFail("unverified")
      } catch let e as OCRFailure {
        XCTAssertEqual(e.canKeep, engine === partial)
        if e.canKeep { XCTAssertEqual(e.pages, [2]) }
      }
      let files = try await store.exports(for: book.id)
      XCTAssertEqual(files.count, 1)
      XCTAssertEqual(try Data(contentsOf: plain), expected)
    }
    let file = try await partial.pdf(entry, store: store, searchable: true, acceptingFailures: [2])
    XCTAssertTrue(exportSummary(file)?.contains("部分页面不可搜索") == true)
    XCTAssertEqual(PDFDocument(url: file)?.pageCount, 2)
    let side = file.deletingPathExtension().appendingPathExtension("json")
    var old = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: side)) as? [String: Any])
    old["verifiedPages"] = nil
    var options = try XCTUnwrap(old["options"] as? [String: Any])
    options["perspective"] = true
    old["options"] = options
    try JSONSerialization.data(withJSONObject: old).write(to: side)
    XCTAssertTrue(exportSummary(file)?.contains("未验证") == true)
  }

  func testTwoSpreadsFourModes() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Spreads", rtl: true)
    try await store.create(book)
    for i in 1...2 { _ = try await store.save(Self.chart(i), book: book, split: 0.5) }
    let entry = try await store.load()[0]
    for whole in [true, false] {
      for search in [false, true] {
        let file = try await Exporter.shared.pdf(
          entry, store: store, searchable: search, originals: whole)
        let doc = try XCTUnwrap(PDFDocument(url: file))
        XCTAssertEqual(doc.pageCount, whole ? 2 : 4)
        if search {
          for i in 0..<doc.pageCount {
            let text = doc.page(at: i)?.string ?? ""
            XCTAssertTrue(text.contains(whole || i % 2 == 0 ? "RIGHT" : "LEFT"))
          }
        }
      }
    }
  }
}

extension ExportMatrixTests {
  func testMixedOrderAfterRemovalResumeAndLayoutChange() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Mixed", rtl: false)
    try await store.create(book)
    _ = try await store.save(Self.chart(1), book: book, split: nil, origin: .imported)
    let removed = try await store.save(Self.chart(2), book: book, split: 0.5)
    _ = try await store.save(Self.chart(3), book: book, split: 0.5)
    let first = try await store.load()[0]
    let old = try await Exporter.shared.pdf(first, store: store, searchable: true)
    let originalPDF = try Data(contentsOf: old)
    try await store.permanentlyDelete(.shot(removed), from: first)
    let reopened = Store(root: root)
    _ = try await reopened.load()
    _ = try await reopened.save(Self.chart(4), book: book, split: nil, unsplit: true)
    let mixed = try await reopened.load()[0]
    XCTAssertEqual(mixed.shots.map(\.number), [1, 3, 4])
    XCTAssertEqual(mixed.outputPages(originals: true).count, 3)
    XCTAssertEqual(mixed.outputPages(originals: false).count, 4)
    try await reopened.setCorrection(.init(rotation: .up, seam: 0.5, rtl: true), for: book.id)
    let corrected = try await reopened.load()[0]
    for whole in [true, false] {
      let expected =
        whole
        ? ["LEFT 1", "LEFT 3", "LEFT 4"] : ["LEFT 1", "RIGHT 3", "LEFT 3", "RIGHT 4", "LEFT 4"]
      for searchable in [true, false] {
        let url = try await Exporter.shared.pdf(
          corrected, store: reopened, searchable: searchable, originals: whole)
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(pdf.pageCount, expected.count)
        XCTAssertEqual(readReceipt(url)?.verifiedPages, expected.count)
        for (i, label) in expected.enumerated() {
          let page = try XCTUnwrap(pdf.page(at: i))
          if searchable {
            XCTAssertTrue(page.string?.contains(label) == true, "page \(i+1)")
          } else {
            XCTAssertEqual(page.numberOfCharacters, 0)
          }
        }
        XCTAssertTrue(pdf.findString("LEFT 2").isEmpty)
        XCTAssertTrue(pdf.findString("RIGHT 2").isEmpty)
      }
    }
    XCTAssertEqual(try Data(contentsOf: old), originalPDF)
  }
}

extension ExportMatrixTests {
  // Fix the recognition input here to isolate encoding from Vision accuracy.
  func testExactHanExtractionAcrossSegments() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Map", rtl: false)
    try await store.create(book)
    let label = "防水 日月 山川"
    let engine = Exporter { _ in
      [Line(text: label, rect: CGRect(x: 0.1, y: 0.4, width: 0.7, height: 0.15), confidence: 1)]
    }
    for i in 1...17 {
      _ = try await store.save(Self.chart(i), book: book, split: nil)
      if i != 1 && i != 17 { continue }
      let entry = try await store.load()[0]
      let url = try await engine.pdf(entry, store: store, searchable: true)
      let doc = try XCTUnwrap(PDFDocument(url: url))
      XCTAssertEqual(doc.pageCount, i)
      XCTAssertEqual(doc.findString(label).count, i)
      if let path = ProcessInfo.processInfo.environment["BOOKSCAN_MATRIX"] {
        try FileManager.default.copyItem(
          at: url, to: URL(fileURLWithPath: path).appending(path: "map-\(i).pdf"))
      }
    }
  }
}
