import CoreImage
import CoreText
import PDFKit
import XCTest

@testable import ScanCore

func syntheticPhoto() throws -> Data {
  let c = try XCTUnwrap(
    CGContext(
      data: nil, width: 400, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  c.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
  c.fill(CGRect(x: 0, y: 0, width: 400, height: 240))
  c.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
  c.fill(CGRect(x: 0, y: 0, width: 140, height: 240))
  let output = NSMutableData()
  let dest = try XCTUnwrap(
    CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
  CGImageDestinationAddImage(dest, try XCTUnwrap(c.makeImage()), nil)
  XCTAssertTrue(CGImageDestinationFinalize(dest))
  return output as Data
}
final class StorageTests: XCTestCase {
  func testRecoveryAndPDF() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let store = Store(root: root)
    let book = Book(title: "Synthetic", rtl: true)
    try await store.create(book)
    let shot = try await store.save(syntheticPhoto(), book: book, split: 0.35)
    XCTAssertNotEqual(shot.pages[0].id, shot.pages[1].id)
    let file = store.original(shot)
    try FileManager.default.moveItem(
      at: file.deletingLastPathComponent(),
      to: store.folder(book.id).appending(path: "Temporary/\(shot.id)"))
    let reopened = Store(root: root)
    let entries = try await reopened.load()
    let entry = try XCTUnwrap(entries.first)
    XCTAssertEqual(entry.count, 2)
    XCTAssertTrue(entry.warnings.isEmpty)
    XCTAssertEqual(try Data(contentsOf: file), try syntheticPhoto())
    let url = try await Exporter.shared.pdf(entry, store: reopened, searchable: false, dpi: 72)
    let pdf = try XCTUnwrap(PDFDocument(url: url))
    XCTAssertEqual(pdf.pageCount, 2)
    XCTAssertEqual(pdf.page(at: 0)?.bounds(for: .mediaBox).width, 260)
    XCTAssertEqual(pdf.page(at: 1)?.bounds(for: .mediaBox).width, 140)
    try Data([1]).write(to: file)
    XCTAssertThrowsError(try Store.checked(file, shot))
    do {
      _ = try await reopened.save(Data(), book: book, split: nil)
      XCTFail()
    } catch {}
  }
  func testInvisibleText() throws {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 400, height: 600)
    let c = try XCTUnwrap(
      CGContext(consumer: try XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
    c.beginPage(mediaBox: &box)
    Line(text: "BookScan", rect: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.1), confidence: 1)
      .draw(c, size: box.size)
    c.endPage()
    c.closePDF()
    let doc = try XCTUnwrap(PDFDocument(data: data as Data))
    let selection = try XCTUnwrap(doc.findString("BookScan").first)
    let bounds = selection.bounds(for: try XCTUnwrap(doc.page(at: 0)))
    XCTAssertEqual(bounds.midX, 120, accuracy: 5)
    XCTAssertEqual(bounds.midY, 330, accuracy: 10)
  }
}

extension StorageTests {
  func testVisionRoundTrip() async throws {
    let c = try XCTUnwrap(
      CGContext(
        data: nil, width: 1400, height: 900, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    c.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 1400, height: 900))
    c.textPosition = CGPoint(x: 120, y: 520)
    let font = CTFontCreateWithName("Helvetica" as CFString, 100, nil)
    let str = NSAttributedString(
      string: "Chapter Seven", attributes: [.init(kCTFontAttributeName as String): font])
    CTLineDraw(CTLineCreateWithAttributedString(str), c)
    let output = NSMutableData()
    let dest = try XCTUnwrap(
      CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(dest, try XCTUnwrap(c.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    let store = Store(root: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let book = Book(title: "Vision synthetic", rtl: false)
    try await store.create(book)
    let s = try await store.save(output as Data, book: book, split: nil)
    let file = try await Exporter.shared.pdf(
      .init(book: book, shots: [s], warnings: []), store: store, searchable: true)
    let doc = try XCTUnwrap(PDFDocument(url: file))
    XCTAssertFalse(doc.findString("Chapter").isEmpty)
    let page = try XCTUnwrap(doc.page(at: 0))
    let selection = try XCTUnwrap(doc.findString("Chapter").first)
    XCTAssertEqual(selection.string, "Chapter")
    XCTAssertTrue(selection.bounds(for: page).contains(CGPoint(x: 65, y: 133)))
    XCTAssertEqual(
      PDFStructure.images(try XCTUnwrap(page.pageRef)),
      [.init(width: 1400, height: 900, filter: "DCTDecode")])
    XCTAssertLessThan(try Data(contentsOf: file).count, 500_000)
    let rotated = CIImage(cgImage: try XCTUnwrap(c.makeImage())).oriented(.right)
    let sideways = try XCTUnwrap(
      Processor.context.pngRepresentation(
        of: rotated, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()))
    let preview = try XCTUnwrap(Processor.context.createCGImage(rotated, from: rotated.extent))
    XCTAssertEqual(try ReadingDirection.infer(preview), .left)
    let inverse = rotated.oriented(.down)
    XCTAssertEqual(
      try ReadingDirection.infer(
        XCTUnwrap(Processor.context.createCGImage(inverse, from: inverse.extent))), .right)
    let spreadBook = Book(title: "Sideways", rtl: false)
    try await store.create(spreadBook)
    let spread = try await store.save(sideways, book: spreadBook, split: 0.2)
    var corrected = spreadBook
    corrected.correction = SpreadCorrection(rotation: .left, seam: 0.7)
    try await store.setCorrection(corrected.correction, for: corrected.id)
    for full in [false, true] {
      let pdf = try await Exporter.shared.pdf(
        .init(book: corrected, shots: [spread], warnings: []), store: store, searchable: true,
        originals: full)
      let document = try XCTUnwrap(PDFDocument(url: pdf))
      XCTAssertEqual(document.pageCount, full ? 1 : 2)
      XCTAssertTrue(document.page(at: 0)?.string?.contains("Chapter") == true)
      XCTAssertEqual(exportSummary(pdf), full ? "可搜索 PDF · 1 页" : "可搜索 PDF · 2 页")
    }
  }
  func testThousandSyntheticPages() async throws {
    let store = Store(root: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let book = Book(title: "Stress synthetic", rtl: false)
    try await store.create(book)
    let data = try syntheticPhoto()
    let start = Date()
    for i in 1...500 {
      _ = try await store.save(data, book: book, split: 0.35)
      if [25, 50, 150, 250, 500].contains(i) {
        let entries = try await store.load()
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.count, i * 2)
        XCTAssertEqual(entry.shots.map(\.number), Array(1...i))
        let file = try await Exporter.shared.pdf(entry, store: store, searchable: false)
        let doc = try XCTUnwrap(PDFDocument(url: file))
        XCTAssertEqual(doc.pageCount, i * 2)
        let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        print("Synthetic pages=\(i*2) bytes=\(bytes) cumulative=\(Date().timeIntervalSince(start))")
      }
    }
  }
}

extension StorageTests {
  func testBackupAndTruncation() async throws {
    let store = Store(root: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let book = Book(title: "Backup", rtl: true)
    try await store.create(book)
    let shot = try await store.save(syntheticPhoto(), book: book, split: 0.35)
    let archive = try await store.backup(.init(book: book, shots: [shot], warnings: []))
    try await store.restore(archive)
    let books = try await store.load()
    XCTAssertEqual(books.count, 2)
    XCTAssertNotEqual(books[0].id, books[1].id)
    XCTAssertEqual(books[0].shots.first?.pages.first?.start, 0.35)
    XCTAssertEqual(books[0].shots.first?.digest, shot.digest)
    let truncated = archive.appendingPathExtension("short")
    try Data(contentsOf: archive).dropLast().write(to: truncated)
    do {
      try await store.restore(truncated)
      XCTFail("truncated archive accepted")
    } catch {}
    let remaining = try await store.load()
    XCTAssertEqual(remaining.count, 2)
  }
}

extension StorageTests {
  func testMissingDirectoryAndInvalidBook() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let store = Store(root: root)
    let book = Book(title: "Fault injection", rtl: false)
    try await store.create(book)
    let first = try await store.save(syntheticPhoto(), book: book, split: nil)
    try FileManager.default.moveItem(
      at: store.original(first).deletingLastPathComponent(), to: root.appending(path: "displaced"))
    try FileManager.default.createDirectory(
      at: root.appending(path: UUID().uuidString), withIntermediateDirectories: false)
    for _ in 0..<2 {
      let entries = try await store.load()
      XCTAssertEqual(entries.count, 1)
      XCTAssertFalse(entries[0].warnings.isEmpty)
      let issues = await store.issues
      XCTAssertEqual(issues.count, 1)
    }
    let later = try await store.save(syntheticPhoto(), book: book, split: nil)
    XCTAssertEqual(later.number, 2)
  }
}

extension StorageTests {
  func testProcessingIgnoresLegacyPerspective() throws {
    let source = try XCTUnwrap(CGImageSourceCreateWithData(syntheticPhoto() as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    for profile in Profile.allCases {
      let result = try Processor.process(image, options: Processing(profile: profile))
      XCTAssertEqual(result.width, 400)
      XCTAssertEqual(result.height, 240)
    }
    let legacy = try JSONDecoder().decode(
      Processing.self,
      from: Data(
        #"{"profile":"原色","perspective":true,"dpi":300,"version":1}"#.utf8))
    XCTAssertTrue(try Processor.process(image, options: legacy) === image)
  }
}

extension StorageTests {
  func testPermanentRemoval() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let store = Store(root: root)
    let b = Book(title: "synthetic", rtl: true)
    let other = Book(title: "other", rtl: false)
    try await store.create(b)
    try await store.create(other)
    let photo = try syntheticPhoto()
    let a = try await store.save(photo, book: b, split: 0.4, origin: .automatic)
    let kept = try await store.save(photo, book: b, split: nil, origin: .manual)
    let foreign = try await store.save(photo, book: other, split: nil)
    let books = try await store.load()
    let old = try XCTUnwrap(books.first { $0.id == b.id })
    let pdf = try await Exporter.shared.pdf(old, store: store, searchable: false)
    let backup = try await store.backup(old)
    do {
      try await store.permanentlyDelete(.shot(foreign), from: old)
      XCTFail()
    } catch {}
    try await store.permanentlyDelete(.shot(a), from: old)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: store.original(a).deletingLastPathComponent().path))
    let reopened = Store(root: root)
    let after = try await reopened.load()
    let book = try XCTUnwrap(after.first { $0.id == b.id })
    XCTAssertEqual(book.count, 1)
    XCTAssertEqual(book.shots.first?.origin, .manual)
    XCTAssertTrue(book.warnings.isEmpty)
    XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
    let files = try await reopened.exports(for: b.id)
    XCTAssertEqual(files.count, 2)
    let record = try XCTUnwrap(files.first { $0.isPDF })
    do {
      try await reopened.deleteExport(record, book: other.id)
      XCTFail()
    } catch {}
    try await reopened.deleteExport(record, book: b.id)
    XCTAssertFalse(FileManager.default.fileExists(atPath: pdf.path))
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: pdf.deletingPathExtension().appendingPathExtension("json").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
    try await reopened.permanentlyDelete(.exports, from: book)
    for file in [pdf, backup] { XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)) }
    _ = try await reopened.load()
    XCTAssertEqual(try Store.checked(store.original(kept), kept), photo)
    let new = try await reopened.save(photo, book: b, split: nil)
    XCTAssertEqual(new.number, 3)
    do {
      try await reopened.permanentlyDelete(.book, from: book)
      XCTFail()
    } catch {}
    let fresh = try await reopened.load()
    let updated = try XCTUnwrap(fresh.first { $0.id == b.id })
    _ = try await reopened.backup(updated)
    try await reopened.permanentlyDelete(.book, from: updated)
    XCTAssertFalse(FileManager.default.fileExists(atPath: store.folder(b.id).path))
    let final = try await reopened.load()
    let issues = await reopened.issues
    XCTAssertTrue(issues.isEmpty)
    XCTAssertEqual(final.map(\.id), [other.id])
    XCTAssertEqual(try Store.checked(store.original(foreign), foreign), photo)
  }
}

extension StorageTests {
  func testRotatedSpreadAndOriginalExport() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let store = Store(root: root)
    let book = Book(title: "Two spreads", rtl: true)
    try await store.create(book)
    let data = try syntheticPhoto()
    for _ in 0..<2 { _ = try await store.save(data, book: book, split: 0.2) }
    let correction = SpreadCorrection(rotation: .left, seam: 0.4, rtl: false)
    try await store.setCorrection(correction, for: book.id)
    let entries = try await store.load()
    let entry = try XCTUnwrap(entries.first)
    XCTAssertEqual(entry.pages(entry.shots[0]).first?.start, 0)
    let split = try await Exporter.shared.pdf(entry, store: store, searchable: false, dpi: 72)
    let whole = try await Exporter.shared.pdf(
      entry, store: store, searchable: false, dpi: 72, originals: true)
    let pages = try XCTUnwrap(PDFDocument(url: split))
    let spreads = try XCTUnwrap(PDFDocument(url: whole))
    XCTAssertEqual(pages.pageCount, 4)
    XCTAssertEqual(spreads.pageCount, 2)
    XCTAssertEqual(pages.page(at: 0)?.bounds(for: .mediaBox).size, CGSize(width: 96, height: 400))
    XCTAssertEqual(pages.page(at: 1)?.bounds(for: .mediaBox).size, CGSize(width: 144, height: 400))
    XCTAssertEqual(
      spreads.page(at: 0)?.bounds(for: .mediaBox).size, CGSize(width: 240, height: 400))
    let backup = try await store.backup(entry)
    try await store.restore(backup)
    let restored = try await store.load()
    XCTAssertEqual(restored.first?.book.correction, correction)
    try await store.setCorrection(nil, for: book.id)
    let reset = try await store.load()
    XCTAssertNil(reset.first { $0.id == book.id }?.book.correction)
    XCTAssertEqual(try Data(contentsOf: store.original(entry.shots[0])), data)
  }
}
