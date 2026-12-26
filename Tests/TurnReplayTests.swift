import XCTest

@testable import ScanCore

/// Synthetic 120x160 luma previews. Patterned rows are deliberately shared across spreads.
final class TurnReplayTests: XCTestCase {
  func spread(_ page: Int, dx: Int = 0, shade: Int = 0) -> [UInt8] {
    var image = [UInt8](repeating: 64, count: 120 * 160)
    for y in 23..<137 {
      for x in 8..<112 {
        let col = (x - 8) % 52
        var luma = col == 0 ? 145 : 222
        if (5..<46).contains(col), (30..<130).contains(y), y % 4 == 0 {
          let pattern = (64...88).contains(y) ? page : 1
          let seed = UInt32(
            truncatingIfNeeded: (x * 523 + y * 131 + pattern * 1999) &* 2_654_435_761)
          if (seed ^ (seed >> 12)) % 5 < 3 { luma -= 70 }
        }
        image[y * 120 + x + dx] = UInt8(luma - shade * (x - 8) / 104)
      }
    }
    return image
  }

  func replay(_ frames: [([UInt8], Bool, Int)]) -> [Int] {
    var gate = CaptureGate()
    var events = [Int]()
    var tick = 0
    for (index, sequence) in frames.enumerated() {
      for _ in 0..<sequence.2 {
        let frame = Sample(
          pixels: sequence.0, time: Double(tick) * 0.2, blocked: sequence.1 ? "手" : nil)
        if gate.observe(frame) {
          events.append(index)
          gate.writing()
          gate.finish(success: true)
        }
        tick += 1
      }
    }
    return events
  }

  func testSimilarPagesWithTurn() {
    let old = spread(1)
    let next = spread(2)
    let occluded = old.enumerated().map { $0.offset % 120 < 49 ? UInt8(75) : $0.element }
    XCTAssertEqual(replay([(old, false, 10), (occluded, true, 4), (next, false, 15)]), [0, 2])
  }
  func testShadowAndNudgeDoNotRecapture() {
    let old = spread(1)
    XCTAssertEqual(
      replay([
        (old, false, 10), (spread(1, shade: 92), false, 12), (old, false, 8),
        (spread(1, dx: 1), false, 10),
      ]), [0])
  }
}

extension TurnReplayTests {
  func testResumeAfterRecoveryAndRestore() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let book = Book(title: "Resume regression", rtl: true)
    let store = Store(root: root)
    try await store.create(book)
    let old = spread(1)
    var gate = CaptureGate()
    for tick in 0...5 {
      _ = gate.observe(Sample(pixels: old, time: Double(tick) / 5))
    }
    XCTAssertEqual(gate.state, .shooting)
    let signature = try XCTUnwrap(gate.pendingSignature)
    gate.writing()
    let data = try syntheticPhoto()
    let shot = try await store.save(data, book: book, split: 0.42, signature: signature)
    gate.finish(success: true)
    let directory = store.original(shot).deletingLastPathComponent()
    try FileManager.default.moveItem(
      at: directory, to: store.folder(book.id).appending(path: "Temporary/\(shot.id)"))
    let restart = Store(root: root)
    let reloaded = try await restart.load()
    let first = try XCTUnwrap(reloaded.first)
    let archive = try await restart.backup(first)
    try await restart.restore(archive)
    let books = try await restart.load()
    XCTAssertEqual(books.count, 2)
    for item in books {
      XCTAssertEqual(item.count, 2)
      XCTAssertEqual(item.lastSignature, signature)
      var resumed = CaptureGate(resuming: item.lastSignature)
      let alternate = spread(2)
      var triggers = [Int]()
      for i in 0..<30 {
        let pixels = i < 12 ? old : alternate
        if resumed.observe(Sample(pixels: pixels, time: Double(i) / 5)) {
          triggers.append(i)
          resumed.writing()
          resumed.finish(success: true)
        }
      }
      XCTAssertEqual(triggers.count, 1)
      XCTAssertGreaterThanOrEqual(triggers.first ?? -1, 16)
    }
    try Data(repeating: 0, count: old.count).write(to: directory.appending(path: "reference.v1"))
    let damaged = try await restart.load()
    let item = try XCTUnwrap(damaged.first(where: { $0.id == book.id }))
    XCTAssertTrue(item.needsReferenceCheck)
    XCTAssertEqual(item.count, 2)
    XCTAssertEqual(try Store.checked(store.original(shot), shot), data)
    var degraded = CaptureGate(
      resuming: item.lastSignature, requiresManual: item.needsReferenceCheck)
    for i in 0..<10 { XCTAssertFalse(degraded.observe(Sample(pixels: old, time: Double(i) / 5))) }
    XCTAssertEqual(degraded.state, .verify)
    XCTAssertTrue(degraded.manual())
    degraded.writing()
    degraded.finish(success: true)
    XCTAssertEqual(degraded.state, .turn)
  }
}

extension TurnReplayTests {
  func testMovingTextMustSettleEvenWhenMeanDeltaIsLow() {
    let old = spread(1)
    let fresh = spread(2)
    XCTAssertLessThan(Sample(pixels: old, time: 0).distance(Sample(pixels: fresh, time: 1)), 3)
    let switching = (0..<12).map { ($0 % 2 == 0 ? old : fresh, false, 1) }
    XCTAssertEqual(replay(switching + [(fresh, false, 10)]), [12])
  }
  func testFiftySpreadsWithHandShadowAndChangingText() {
    var sequences = [([UInt8], Bool, Int)]()
    var expected = [Int]()
    for page in 1...50 {
      let spread = spread(page)
      expected.append(sequences.count)
      sequences.append((spread, false, 8))
      let shadow = spread.map { UInt8(Int($0) * 3 / 4) }
      sequences.append((shadow, false, 7))
      let hand = spread.enumerated().map { $0.offset % 120 < 50 ? UInt8(80) : $0.element }
      sequences.append((hand, true, 3))
    }
    XCTAssertEqual(replay(sequences), expected)
  }
  func testLumaDownsamplePaddedBuffer() throws {
    var bytes = [UInt8](repeating: 255, count: 256 * 320)
    for y in 0..<320 {
      for x in 0..<240 { bytes[y * 256 + x] = x < 120 ? 40 : 210 }
    }
    let raster = try bytes.withUnsafeMutableBytes { buffer in
      try PageSignature.sample(
        plane: XCTUnwrap(buffer.baseAddress), width: 240, height: 320, rowBytes: 256)
    }
    XCTAssertEqual(raster.count, 19200)
    XCTAssertEqual(raster[120 * 75 + 16], 40)
    XCTAssertEqual(raster[120 * 75 + 106], 210)
  }
}
