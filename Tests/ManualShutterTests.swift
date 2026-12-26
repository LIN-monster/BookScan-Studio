import PDFKit
import XCTest

@testable import ScanCore

final class ManualShutterTests: XCTestCase {
  func testFinishWaitsForTheAcceptedRequestAndBlocksLateTaps() {
    for beforeCallback in [true, false] {
      var shutter = ManualShutter()
      XCTAssertTrue(shutter.press(9))
      if !beforeCallback { XCTAssertTrue(shutter.receive(9)) }
      shutter.finish(acknowledgingFailure: false)
      XCTAssertFalse(shutter.canDismiss)
      XCTAssertTrue(shutter.busy)
      if beforeCallback {
        XCTAssertEqual(shutter.status, "拍摄中，待保存 1 张")
        XCTAssertTrue(shutter.receive(9))
      }
      XCTAssertEqual(shutter.status, "正在保存 1 张，保存后返回")
      XCTAssertFalse(shutter.commit(8))
      XCTAssertFalse(shutter.canDismiss)
      XCTAssertFalse(shutter.press(10))
      XCTAssertTrue(shutter.commit(9))
      XCTAssertTrue(shutter.canDismiss)
      XCTAssertFalse(shutter.busy)
      XCTAssertFalse(shutter.press(10))
    }
    var idle = ManualShutter()
    idle.finish(acknowledgingFailure: false)
    XCTAssertTrue(idle.canDismiss)
    XCTAssertFalse(idle.press(1))
  }

  func testFailureRequiresVisibleAcknowledgementEvenIfFinishWasQueued() {
    var shutter = ManualShutter()
    XCTAssertTrue(shutter.press(7))
    shutter.finish(acknowledgingFailure: false)
    shutter.fail()
    XCTAssertFalse(shutter.canDismiss)
    shutter.finish(acknowledgingFailure: false)
    XCTAssertFalse(shutter.canDismiss)
    XCTAssertFalse(shutter.receive(7))
    shutter.finish(acknowledgingFailure: true)
    XCTAssertTrue(shutter.canDismiss)
  }

  func testOneWritePerAcceptedPress() {
    var shutter = ManualShutter()
    XCTAssertFalse(shutter.receive(1))
    XCTAssertFalse(shutter.commit(1))
    for id: Int64 in [100, 101] {
      XCTAssertTrue(shutter.press(id))
      XCTAssertFalse(shutter.press(id + 1))
      XCTAssertFalse(shutter.receive(id - 1))
      XCTAssertFalse(shutter.commit(id))
      XCTAssertTrue(shutter.receive(id))
      XCTAssertFalse(shutter.receive(id))
      XCTAssertFalse(shutter.press(id + 1))
      XCTAssertFalse(shutter.commit(id - 1))
      XCTAssertTrue(shutter.commit(id))
      XCTAssertFalse(shutter.commit(id))
      XCTAssertTrue(shutter.ready)
    }
    XCTAssertTrue(shutter.press(102))
    shutter.fail()
    XCTAssertFalse(shutter.receive(102))
    XCTAssertFalse(shutter.commit(102))
    XCTAssertFalse(shutter.press(103))
  }

  func testUncertainManualSpreadPreservesPhotoAndCanBeSplitLater() async throws {
    let store = Store(root: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let book = Book(title: "Manual", rtl: false)
    let data = try syntheticPhoto()
    try await store.create(book)
    let shot = try await store.save(data, book: book, split: nil, origin: .manual, unsplit: true)
    let single = try await store.save(data, book: book, split: nil, origin: .manual)
    let old = try await store.load()
    XCTAssertEqual(old.first?.count, 2)
    let correction = SpreadCorrection(rotation: .up, seam: 0.35, rtl: true)
    try await store.setCorrection(correction, for: book.id)
    let updated = try await store.load()
    let entry = try XCTUnwrap(updated.first)
    XCTAssertEqual(entry.count, 3)
    XCTAssertEqual(entry.pages(shot).first?.id, shot.pendingSide)
    XCTAssertEqual(entry.pages(single).count, 1)
    XCTAssertEqual(try Store.checked(store.original(shot), shot), data)
    let archive = try await store.backup(entry)
    try await store.restore(archive)
    let books = try await store.load()
    XCTAssertEqual(books.count, 2)
    for record in books {
      let pdf = try await Exporter.shared.pdf(record, store: store, searchable: false, dpi: 72)
      let doc = try XCTUnwrap(PDFDocument(url: pdf))
      XCTAssertEqual(doc.pageCount, 3)
      XCTAssertEqual(
        (0...2).compactMap { doc.page(at: $0)?.bounds(for: .mediaBox).width }, [260, 140, 400])
      XCTAssertEqual(exportSummary(pdf), "图像 PDF · 3 页")
    }
  }
}
