import PDFKit
import XCTest

@testable import ScanCore

final class AxisTests: XCTestCase {
  func sideways(offset: Int = 73, drift: Int = 9, step: Bool = false) -> [UInt8] {
    var pixels = [UInt8](repeating: 25, count: 120 * 160)
    for x in 9..<111 {
      let seam = offset + (x - 9) * drift / 102
      for y in 13..<147 {
        let paper = step && y >= seam ? 150 : 214
        pixels[y * 120 + x] = UInt8(!step && abs(y - seam) < 2 ? 71 : paper)
      }
    }
    return pixels
  }
  func testHorizontalFoldAndOverlay() throws {
    for step in [false, true] {
      for drift in [-8, 0, 9] {
        let layout = try XCTUnwrap(
          PaperOutline.resolve(sideways(drift: drift, step: step), vision: [], spread: true))
        XCTAssertEqual(layout.turn, .left)
        let line = try XCTUnwrap(layout.cameraLine)
        XCTAssertEqual(line.top, 73.0 / 160, accuracy: 0.014)
        XCTAssertEqual(line.bottom, Double(73 + drift) / 160, accuracy: 0.014)
        let right = layout.reading(.right)
        XCTAssertEqual(right.cameraFrame.minX, layout.cameraFrame.minX, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(right.cameraLine).middle, line.middle, accuracy: 0.001)
        XCTAssertTrue(layout.moved(from: right))
      }
    }
  }
  func testHalfPageContainingVerticalRuleDoesNotTrigger() {
    var pixels = sideways(offset: 72, drift: 0, step: true)
    for x in 0..<120 {
      for y in 0..<160 {
        if x < 9 || x >= 111 { pixels[y * 120 + x] = 175 }
        if y < 72 && abs(x - 55) < 2 { pixels[y * 120 + x] = 48 }
      }
    }
    let vision = [CGRect(x: 0.05, y: 0.55, width: 0.90, height: 0.36)]
    XCTAssertNil(PaperOutline.resolve(pixels, vision: vision, spread: true)?.spine)
    XCTAssertNil(PaperOutline.resolve([], vision: vision, spread: true))
  }
  func testTwoStackedVisionBoxes() throws {
    var pixels = sideways(offset: 80, drift: 0)
    for i in pixels.indices where pixels[i] == 25 { pixels[i] = 205 }
    let boxes = [
      CGRect(x: 0.075, y: 0.08, width: 0.85, height: 0.41),
      CGRect(x: 0.075, y: 0.51, width: 0.85, height: 0.41),
    ]
    let layout = try XCTUnwrap(PaperOutline.resolve(pixels, vision: boxes, spread: true))
    XCTAssertEqual(layout.turn, .left)
    XCTAssertEqual(try XCTUnwrap(layout.spine).middle, 0.5, accuracy: 0.015)
    XCTAssertNil(PaperOutline.resolve(pixels, vision: boxes, spread: false)?.turn)
  }
  func testHorizontalRestoreAndRendering() async throws {
    let store = Store(root: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let book = Book(title: "Axis", rtl: false)
    try await store.create(book)
    let frame = CGRect(x: 0, y: 0, width: 1, height: 1)
    for turn in [QuarterTurn.left, .right] {
      let layout = BookLayout(
        frame: frame, spine: Spine(top: 0.4, bottom: 0.4), manual: true, turn: .left
      ).reading(turn)
      _ = try await store.save(
        syntheticPhoto(), book: book, split: layout.spine?.middle, layout: layout)
    }
    let books = try await store.load()
    let archive = try await store.backup(XCTUnwrap(books.first))
    try await store.restore(archive)
    let entries = try await store.load()
    XCTAssertEqual(entries.count, 2)
    for entry in entries {
      XCTAssertEqual(entry.shots.compactMap { $0.layout?.turn }, [.left, .right])
      let pdf = try await Exporter.shared.pdf(entry, store: store, searchable: false, dpi: 72)
      let doc = try XCTUnwrap(PDFDocument(url: pdf))
      XCTAssertEqual(doc.pageCount, 4)
      XCTAssertEqual(
        (0..<4).compactMap { doc.page(at: $0)?.bounds(for: .mediaBox).width }, [96, 144, 144, 96])
      XCTAssertEqual(doc.page(at: 0)?.bounds(for: .mediaBox).height, 400)
    }
  }
}

extension AxisTests {
  func testFiftyHorizontalTurns() throws {
    var gate = CaptureGate()
    var captures = [Int]()
    for n in 0..<50 {
      let seam = 70 + n / 5
      var pixels = sideways(offset: seam, drift: 3)
      for x in stride(from: 17, to: 104, by: 4) {
        for y in 24..<137 where abs(y - seam) > 10 {
          let seed = UInt32(truncatingIfNeeded: (x * 523 + y * 131 + n * 1999) &* 2_654_435_761)
          if (seed ^ (seed >> 12)) % 5 < 3 { pixels[120 * y + x] = 120 }
        }
      }
      let layout = try XCTUnwrap(PaperOutline.resolve(pixels, vision: [], spread: true))
      XCTAssertEqual(layout.turn, .left)
      XCTAssertEqual(try XCTUnwrap(layout.spine).middle, Double(seam + 1) / 160, accuracy: 0.018)
      for tick in 0..<17 {
        let occluded = tick < 4
        let sample = Sample(
          pixels: occluded ? [UInt8](repeating: 80, count: 19200) : pixels,
          time: Double(17 * n + tick) * 0.2, blocked: occluded ? "手" : nil)
        if gate.observe(sample) {
          XCTAssertGreaterThanOrEqual(tick, 8)
          gate.writing()
          gate.finish(success: true)
          captures.append(n)
        }
      }
    }
    XCTAssertEqual(captures, Array(0..<50))
  }
}
