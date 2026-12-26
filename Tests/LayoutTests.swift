import PDFKit
import XCTest

@testable import ScanCore

final class LayoutTests: XCTestCase {
  let frame = CGRect(x: 0.05, y: 0.2, width: 0.8, height: 0.6)
  func book(_ lines: [Spine]) -> [UInt8] {
    var image = [UInt8](repeating: 50, count: 120 * 160)
    for y in 32..<128 {
      let t = (Double(y - 32) + 0.5) / 96
      for x in 6..<102 {
        image[y * 120 + x] = (y % 5 == 0 && x % 6 != 0) ? 150 : 223
      }
      if y % 8 == 0 { continue }
      for line in lines {
        let pos = Int(((line.top * (1 - t) + line.bottom * t) * 120).rounded())
        for dx in -1...1 { image[y * 120 + pos + dx] = dx == 0 ? 90 : 145 }
      }
    }
    return image
  }
  func testSlantedOffsetAndReversedSpines() throws {
    for line in [
      Spine(top: 0.31, bottom: 0.44), Spine(top: 0.57, bottom: 0.45),
      Spine(top: 0.40, bottom: 0.40),
    ] {
      let found = try XCTUnwrap(SpineDetector.fit(book([line]), width: 120, frame: frame))
      XCTAssertEqual(found.top, line.top, accuracy: 0.01)
      XCTAssertEqual(found.bottom, line.bottom, accuracy: 0.01)
    }
  }
  func testAmbiguousOrAbsentLineDoesNotGuess() {
    for lines in [[], [Spine(top: 0.35, bottom: 0.35), Spine(top: 0.53, bottom: 0.53)]] {
      XCTAssertNil(SpineDetector.fit(book(lines), width: 120, frame: frame))
    }
  }
  func testAdjacentPagesAndMissingHalf() throws {
    let left = CGRect(x: 0.05, y: 0.25, width: 0.35, height: 0.6)
    let right = CGRect(x: 0.42, y: 0.26, width: 0.49, height: 0.58)
    let merged = try XCTUnwrap(BookLayout.outerFrame(vision: [right, left], spread: true))
    XCTAssertEqual(merged.minY, 0.15, accuracy: 0.001)
    XCTAssertEqual(merged.maxX, 0.91, accuracy: 0.001)
    XCTAssertNil(BookLayout.outerFrame(vision: [left], spread: true))
    XCTAssertNotNil(BookLayout.outerFrame(vision: [left], spread: false))
    XCTAssertNil(
      BookLayout.outerFrame(vision: [left, right.offsetBy(dx: 0.12, dy: 0)], spread: true))
  }
}

extension LayoutTests {
  func testAngledCropRetainsBothSidesAndOrderOnRestore() async throws {
    let store = Store(root: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let project = Book(title: "Slanted synthetic", rtl: true)
    try await store.create(project)
    let line = Spine(top: 0.30, bottom: 0.50)
    let area = BookLayout(
      frame: CGRect(x: 0.05, y: 0.1, width: 0.85, height: 0.8), spine: line, manual: true)
    let bytes = try syntheticPhoto()
    let s = try await store.save(bytes, book: project, split: line.middle, layout: area)
    XCTAssertEqual(s.pages.first?.start, line.middle)
    let item = LibraryEntry(book: project, shots: [s], warnings: [])
    let backup = try await store.backup(item)
    try await store.restore(backup)
    let books = try await store.load()
    XCTAssertEqual(books.count, 2)
    for entry in books {
      let shot = try XCTUnwrap(entry.shots.first)
      XCTAssertEqual(shot.layout, area)
      XCTAssertEqual(try Store.checked(store.original(shot), shot), bytes)
      let pdf = try await Exporter.shared.pdf(entry, store: store, searchable: false, dpi: 72)
      let doc = try XCTUnwrap(PDFDocument(url: pdf))
      XCTAssertEqual(doc.pageCount, 2)
      XCTAssertEqual(doc.page(at: 0)?.bounds(for: .mediaBox).width, 240)
      XCTAssertEqual(doc.page(at: 1)?.bounds(for: .mediaBox).width, 180)
      XCTAssertEqual(doc.page(at: 0)?.bounds(for: .mediaBox).height, 192)
    }
  }

  func testAngledMaskUsesTopLeftOriginAndNoLostStrip() throws {
    let c = try XCTUnwrap(
      CGContext(
        data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    c.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
    let source = try XCTUnwrap(c.makeImage())
    let area = BookLayout(
      frame: CGRect(x: 0, y: 0, width: 1, height: 1), spine: Spine(top: 0.35, bottom: 0.65),
      manual: true)
    let left = try area.crop(source, right: false)
    let right = try area.crop(source, right: true)
    XCTAssertEqual(left.width, 65)
    XCTAssertEqual(right.width, 65)
    let l = try XCTUnwrap(left.dataProvider?.data)
    let r = try XCTUnwrap(right.dataProvider?.data)
    let a = try XCTUnwrap(CFDataGetBytePtr(l))
    let b = try XCTUnwrap(CFDataGetBytePtr(r))
    for y in 0..<100 {
      let seam = 35.0 + Double(y) * 0.3
      for x in 35..<65 {
        let lumaL = Int(a[y * left.bytesPerRow + 4 * x])
        let lumaR = Int(b[y * right.bytesPerRow + 4 * (x - 35)])
        if Double(x) < seam - 1 {
          XCTAssertEqual(lumaL, 0)
          XCTAssertEqual(lumaR, 255)
        }
        if Double(x) > seam + 1 {
          XCTAssertEqual(lumaL, 255)
          XCTAssertEqual(lumaR, 0)
        }
        XCTAssertEqual(lumaL + lumaR, 255, accuracy: 3)
      }
    }
  }
}

extension LayoutTests {
  func testEXIFRotationBeforeBookSplit() async throws {
    let store = Store(root: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let project = Book(title: "Synthetic EXIF", rtl: false)
    try await store.create(project)
    let source = try XCTUnwrap(CGImageSourceCreateWithData(syntheticPhoto() as CFData, nil))
    let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    for orientation in 1...8 {
      let data = NSMutableData()
      let destination = try XCTUnwrap(
        CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
      CGImageDestinationAddImage(
        destination, img, [kCGImagePropertyOrientation: orientation] as CFDictionary)
      XCTAssertTrue(CGImageDestinationFinalize(destination))
      let layout = BookLayout(
        frame: CGRect(x: 0, y: 0, width: 1, height: 1), spine: Spine(top: 0.4, bottom: 0.4),
        manual: true)
      let shot = try await store.save(data as Data, book: project, split: 0.4, layout: layout)
      let first = try Imaging.render(store.original(shot), shot: shot, page: shot.pages[0])
      let second = try Imaging.render(store.original(shot), shot: shot, page: shot.pages[1])
      XCTAssertEqual(first.width, orientation < 5 ? 160 : 96)
      XCTAssertEqual(second.width, orientation < 5 ? 240 : 144)
      XCTAssertEqual(first.height, orientation < 5 ? 240 : 400)
      let gray = try XCTUnwrap(
        CGContext(
          data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
      gray.draw(
        first, in: CGRect(x: -10, y: 11 - first.height, width: first.width, height: first.height))
      let value = try XCTUnwrap(gray.data).load(as: UInt8.self)
      XCTAssertEqual(
        value < 128, [1, 4, 5, 6].contains(orientation), "orientation \\(orientation)")
    }
  }
}

extension LayoutTests {
  func testCurvedBookWithoutVisionRectangle() throws {
    let seam = Spine(top: 0.38, bottom: 0.44)
    var pixels = book([seam])
    for x in 6..<102 {
      let inset = Int((sin(Double(x) / 8) + 1) * 1.8)
      for row in 0..<inset {
        pixels[(32 + row) * 120 + x] = 50
        pixels[(127 - row) * 120 + x] = 50
      }
    }
    for observations in [[], [CGRect(x: 0.09, y: 0.28, width: 0.49, height: 0.45)]] {
      let found = try XCTUnwrap(PaperOutline.resolve(pixels, vision: observations, spread: true))
      XCTAssertEqual(found.frame.minX, 0.05, accuracy: 0.02)
      XCTAssertEqual(found.frame.maxX, 0.85, accuracy: 0.02)
      XCTAssertEqual(try XCTUnwrap(found.spine).middle, seam.middle, accuracy: 0.015)
    }
  }
  func testSilhouetteRejectsClippingFlatFieldAndMissingCorner() {
    let original = book([Spine(top: 0.4, bottom: 0.4)])
    var clipped = original
    var corner = original
    for y in 32..<128 { for x in 0..<7 { clipped[y * 120 + x] = 220 } }
    for y in 32..<54 { for x in 6..<28 { corner[y * 120 + x] = 50 } }
    for pixels in [clipped, corner, [UInt8](repeating: 180, count: 19200)] {
      XCTAssertNil(PaperOutline.detect(pixels, spread: true))
    }
  }
}

extension LayoutTests {
  func testNoRectanglesThroughAutomaticGateAndStore() async throws {
    let store = Store(root: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let project = Book(title: "Synthetic fixed camera", rtl: false)
    try await store.create(project)
    let line = Spine(top: 0.38, bottom: 0.44)
    let paper = book([line])
    var gate = CaptureGate()
    var events = [Int]()
    for i in 0..<3 {
      var pixels = paper
      for y in stride(from: 45, through: 105, by: 4) {
        for x in 15..<92 where abs(x - 50) > 9 && (x + y + i) % 3 == 0 { pixels[y * 120 + x] = 80 }
      }
      let layout = try XCTUnwrap(PaperOutline.resolve(pixels, vision: [], spread: true))
      let spine = try XCTUnwrap(layout.spine)
      for frame in 0..<15 {
        let sample = Sample(
          pixels: pixels, time: Double(i * 15 + frame) * 0.2, blocked: frame < 3 ? "手" : nil)
        if gate.observe(sample) {
          XCTAssertGreaterThanOrEqual(frame, 7)
          events.append(i)
          let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
          let image = try XCTUnwrap(
            CGImage(
              width: 120, height: 160, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 120,
              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
          let bytes = NSMutableData()
          let dest = try XCTUnwrap(
            CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
          CGImageDestinationAddImage(dest, image, nil)
          XCTAssertTrue(CGImageDestinationFinalize(dest))
          gate.writing()
          _ = try await store.save(
            bytes as Data, book: project, split: spine.middle, signature: gate.pendingSignature,
            layout: layout)
          gate.finish(success: true)
        }
      }
    }
    XCTAssertEqual(events, [0, 1, 2])
    let entries = try await store.load()
    XCTAssertEqual(entries.first?.count, 6)
    let pdf = try await Exporter.shared.pdf(
      XCTUnwrap(entries.first), store: store, searchable: false)
    XCTAssertEqual(PDFDocument(url: pdf)?.pageCount, 6)
  }
}

extension LayoutTests {
  func testTwoOriginalsAndFourPageViews() async throws {
    let store = Store(root: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let project = Book(title: "Two synthetic spreads", rtl: false)
    try await store.create(project)
    let area = BookLayout(
      frame: CGRect(x: 0, y: 0, width: 1, height: 1), spine: Spine(top: 0.35, bottom: 0.35),
      manual: true)
    for _ in 1...2 {
      _ = try await store.save(syntheticPhoto(), book: project, split: 0.35, layout: area)
    }
    let items = try await store.load()
    let entry = try XCTUnwrap(items.first)
    XCTAssertEqual(entry.shots.count, 2)
    XCTAssertEqual(entry.count, 4)
    for shot in entry.shots {
      let full = try Imaging.render(store.original(shot), shot: shot, page: nil)
      let views = try shot.pages.map {
        try Imaging.render(store.original(shot), shot: shot, page: $0).width
      }
      XCTAssertEqual(full.width, 400)
      XCTAssertEqual(views, [140, 260])
    }
  }
}

extension LayoutTests {
  func testShutterSpineIntersections() throws {
    for (y, height, a, b) in [
      (0.2, 0.6, 0.45, 0.55), (0.2, 0.6, 0.55, 0.45), (0.2, 0.6, 0.37, 0.37),
      (0.1, 0.55, 0.31, 0.42), (0.0, 1.0, 0.4, 0.52),
    ] {
      let area = BookLayout(frame: CGRect(x: 0.1, y: y, width: 0.8, height: height),
        spine: Spine(top: a, bottom: b), manual: false)
      let full = try XCTUnwrap(BookLayout.forManualShutter(area, spread: true, fresh: true))
      let line = try XCTUnwrap(full.spine)
      for t in [0.0, 0.5, 1.0] {
        let row = y + t * height
        let actual = (1 - row) * (4000 * line.top).rounded() + row * (4000 * line.bottom).rounded()
        XCTAssertEqual(actual, 4000 * ((1 - t) * a + t * b), accuracy: 1)
      }
      var rotated = area
      rotated.turn = .right
      XCTAssertNil(BookLayout.forManualShutter(rotated, spread: true, fresh: true))
      rotated.manual = true
      XCTAssertEqual(BookLayout.forManualShutter(rotated, spread: true, fresh: false), rotated)
    }
    let unsafe = BookLayout(frame: CGRect(x: 0.1, y: 0.6, width: 0.8, height: 0.25),
      spine: Spine(top: 0.26, bottom: 0.39), manual: false)
    XCTAssertNil(BookLayout.forManualShutter(unsafe, spread: true, fresh: true))
  }
}

extension LayoutTests {
  func testSlopedSeamMarkersInPublishedPDFs() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let detected = BookLayout(frame: CGRect(x: 0.1, y: 0.2, width: 0.8, height: 0.6),
      spine: Spine(top: 0.45, bottom: 0.55), manual: false)
    let full = try XCTUnwrap(BookLayout.forManualShutter(detected, spread: true, fresh: true))
    let c = try XCTUnwrap(CGContext(data: nil, width: 1600, height: 900, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let source = try XCTUnwrap(CGImageSourceCreateWithData(ExportMatrixTests.chart(7) as CFData, nil))
    c.draw(try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)),
           in: CGRect(x: 0, y: 0, width: 1600, height: 900))
    // Dots on either side of the original guide, independent of the extrapolation.
    let marks = [(720, 180), (800, 450), (880, 720)]
    for (x, y) in marks {
      for offset in [-12, 12] {
        c.setFillColor(gray: offset < 0 ? 0 : 0.45, alpha: 1)
        c.fill(CGRect(x: x + offset - 4, y: 900 - y - 4, width: 8, height: 8))
      }
    }
    let bytes = NSMutableData()
    let dest = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(dest, try XCTUnwrap(c.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    for rtl in [false, true] {
      let book = Book(title: "Seam", rtl: rtl)
      try await store.create(book)
      let shot = try await store.save(bytes as Data, book: book, split: full.spine?.middle, layout: full)
      let entry = try await store.load(only: book.id)[0]
      for ocr in [false, true] {
        let url = try await Exporter.shared.pdf(entry, store: store, searchable: ocr, dpi: 72)
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(pdf.pageCount, 2)
        for i in 0..<2 {
          let right = (i == 0) == rtl
          let page = try XCTUnwrap(pdf.page(at: i))
          if ocr { XCTAssertTrue(page.string?.contains(right ? "RIGHT" : "LEFT") == true) }
          let ref = try XCTUnwrap(page.pageRef)
          let width = Int(page.bounds(for: .mediaBox).width.rounded())
          guard width == 933 else { return XCTFail("Unexpected page width") }
          let gray = try XCTUnwrap(CGContext(data: nil, width: width, height: 900,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
          gray.drawPDFPage(ref)
          let pixels = try XCTUnwrap(gray.data).assumingMemoryBound(to: UInt8.self)
          for (x, y) in marks {
            let center = y * gray.bytesPerRow + x - (right ? 667 : 0)
            XCTAssertLessThan(pixels[center + (right ? 12 : -12)], right ? 190 : 50)
            XCTAssertGreaterThan(pixels[center + (right ? -12 : 12)], 235)
          }
          // Compare the PDF stream against one fresh ImageIO encode at the same settings.
          let image = try PDFImage.render(store.original(shot), shot: shot, page: shot.pages[i],
            correction: nil, options: Processing(profile: .original, dpi: 72))
          let jpeg = NSMutableData()
          let encoder = try XCTUnwrap(CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil))
          CGImageDestinationAddImage(encoder, image.raster,
            [kCGImageDestinationLossyCompressionQuality: image.quality] as CFDictionary)
          XCTAssertTrue(CGImageDestinationFinalize(encoder))
          XCTAssertNotNil(try Data(contentsOf: url).range(of: jpeg as Data))
        }
      }
    }
  }
}
