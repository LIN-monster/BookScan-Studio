import CryptoKit
import PDFKit
import XCTest

@testable import ScanCore

private extension Store {
  // Hold validation until the second request reaches the same exporter.
  func holdForOverlap(_ ready: XCTestExpectation, until release: DispatchSemaphore) {
    ready.fulfill()
    XCTAssertEqual(release.wait(timeout: .now() + 10), .success)
  }
}

final class IntegrityTests: XCTestCase {
  func testOverlappingExportRejectedAndRetryReusesFinishedFile() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Overlap", rtl: false)
    try await store.create(book)
    _ = try await store.save(syntheticPhoto(), book: book, split: nil)
    let entry = try await store.load()[0]
    let engine = Exporter()
    let ready = expectation(description: "Store occupied")
    let started = expectation(description: "First export active")
    let release = DispatchSemaphore(value: 0)
    let hold = Task { await store.holdForOverlap(ready, until: release) }
    await fulfillment(of: [ready], timeout: 3)
    let first = Task {
      try await engine.pdf(entry, store: store, searchable: false) { message in
        if message == "正在核对照片" { started.fulfill() }
      }
    }
    await fulfillment(of: [started], timeout: 3)
    do {
      defer { release.signal() }
      _ = try await engine.pdf(entry, store: store, searchable: true)
      XCTFail("Overlapping request accepted")
    } catch {
      XCTAssertEqual(error.localizedDescription, "本书正在导出")
    }
    await hold.value
    let url = try await first.value
    let retry = try await engine.pdf(entry, store: store, searchable: false)
    XCTAssertEqual(retry, url)
    XCTAssertEqual(PDFDocument(url: url)?.pageCount, 1)
    let files = try await store.exports(for: book.id)
    XCTAssertEqual(files.count, 1)
  }

  func testMissingAndStaleCannotReuseOrPublish() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Integrity", rtl: false)
    try await store.create(book)
    for _ in 1...3 { _ = try await store.save(syntheticPhoto(), book: book, split: nil) }
    let entry = try await store.load()[0]
    let file = try await Exporter.shared.pdf(entry, store: store, searchable: false)
    let original = try Data(contentsOf: file)
    _ = try await store.backup(entry)
    let photo = store.original(entry.shots[1])
    let metadata = photo.deletingLastPathComponent().appending(path: "shot.json")
    for target in [metadata, photo, photo] {
      let bytes = try Data(contentsOf: target)
      if target == photo
        && !FileManager.default.fileExists(atPath: root.appending(path: "marker").path)
      {
        try FileManager.default.removeItem(at: target)
        try Data().write(to: root.appending(path: "marker"))
      } else {
        try Data([1]).write(to: target)
      }
      let fresh = try await store.load()[0]
      for input in [entry, fresh] {
        for search in [false, true] {
          do {
            _ = try await Exporter.shared.pdf(input, store: store, searchable: search)
            XCTFail("incomplete export")
          } catch { XCTAssertTrue(error.localizedDescription.contains("2")) }
        }
        do {
          _ = try await store.backup(input)
          XCTFail("incomplete backup")
        } catch {}
      }
      XCTAssertEqual(try Data(contentsOf: file), original)
      XCTAssertEqual(PDFDocument(url: file)?.pageCount, 3)
      try bytes.write(to: target)
    }
    _ = try await store.load()
    try await store.permanentlyDelete(.shot(entry.shots[1]), from: entry)
    let remaining = try await store.load()[0]
    let new = try await Exporter.shared.pdf(remaining, store: store, searchable: false)
    XCTAssertEqual(PDFDocument(url: new)?.pageCount, 2)
  }

  func testMetadataOnlyAndUnknownStaging() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Stage", rtl: false)
    try await store.create(book)
    let shot = try await store.save(syntheticPhoto(), book: book, split: nil)
    let dir = store.folder(book.id).appending(path: "Temporary/\(shot.id)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    try JSONEncoder().encode(shot).write(to: dir.appending(path: "shot.json"))
    let unknown = dir.appending(path: "unknown")
    try Data([1]).write(to: unknown)
    let blocked = try await store.load()[0]
    XCTAssertFalse(blocked.warnings.isEmpty)
    XCTAssertTrue(FileManager.default.fileExists(atPath: unknown.path))
    try FileManager.default.removeItem(at: unknown)
    let clean = try await store.load()[0]
    XCTAssertTrue(clean.warnings.isEmpty)
    try await store.permanentlyDelete(.book, from: clean)
  }
}

extension IntegrityTests {
  func testCaptureInFlightAndExplicitRecovery() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Requests", rtl: false)
    try await store.create(book)
    let bytes = try syntheticPhoto()
    for n in 1...10 {
      let id = UUID()
      let old = try await store.load()[0]
      try await store.beginCapture(book.id, request: id)
      do {
        _ = try await store.backup(old)
        XCTFail("in flight")
      } catch {}
      let shot = try await store.save(bytes, book: book, split: nil, origin: .manual, request: id)
      XCTAssertEqual(shot.number, n)
    }
    try await store.beginCapture(book.id, request: UUID())
    let reopened = Store(root: root)
    let entry = try await reopened.load()[0]
    XCTAssertEqual(entry.shots.count, 10)
    XCTAssertEqual(entry.unfinished.values.first, 11)
    do {
      _ = try await Exporter.shared.pdf(entry, store: reopened, searchable: false)
      XCTFail()
    } catch {}
    try await reopened.acknowledge(entry)
    let ready = try await reopened.load()[0]
    let url = try await Exporter.shared.pdf(ready, store: reopened, searchable: false)
    XCTAssertEqual(PDFDocument(url: url)?.pageCount, 10)
    for shot in ready.shots {
      XCTAssertEqual(try Store.checked(reopened.original(shot), shot), bytes)
    }
  }
}

extension IntegrityTests {
  func testRevalidationRejectsChangedCorrectionAndDeletedBook() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Snapshot", rtl: false)
    let other = Book(title: "Other", rtl: false)
    try await store.create(book)
    try await store.create(other)
    _ = try await store.save(syntheticPhoto(), book: book, split: 0.5)
    let frozen = try await store.load(only: book.id)[0]
    let photo = try await store.save(syntheticPhoto(), book: other, split: nil)
    let file = try await Exporter.shared.pdf(frozen, store: store, searchable: false)
    let expected = try Data(contentsOf: file)
    try await store.setCorrection(SpreadCorrection(rotation: .up, seam: 0.6), for: book.id)
    do {
      _ = try await Exporter.shared.pdf(frozen, store: store, searchable: false)
      XCTFail()
    } catch {}
    let current = try await store.load(only: book.id)[0]
    XCTAssertTrue(current.latestPDF?.contains("已更新") == true)
    XCTAssertEqual(try Data(contentsOf: file), expected)
    try await store.permanentlyDelete(.book, from: current)
    let temp = root.appending(path: "fake.partial")
    try Data([1]).write(to: temp)
    do {
      try await store.publish(current, temp: temp, final: file, receipt: Data())
      XCTFail()
    } catch {}
    XCTAssertFalse(FileManager.default.fileExists(atPath: store.folder(book.id).path))
    XCTAssertEqual(try Store.checked(store.original(photo), photo), try syntheticPhoto())
  }
  func testOptionalReferenceDoesNotBlockPDFOrBackup() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Reference", rtl: false)
    try await store.create(book)
    let signature = try XCTUnwrap(
      PageSignature(Data(repeating: 1, count: PageSignature.width * PageSignature.height)))
    let shot = try await store.save(syntheticPhoto(), book: book, split: nil, signature: signature)
    try FileManager.default.removeItem(
      at: store.original(shot).deletingLastPathComponent().appending(path: "reference.v1"))
    let entry = try await store.load()[0]
    XCTAssertTrue(entry.needsReferenceCheck)
    XCTAssertTrue(entry.warnings.isEmpty)
    _ = try await store.backup(entry)
    let file = try await Exporter.shared.pdf(entry, store: store, searchable: false)
    XCTAssertEqual(PDFDocument(url: file)?.pageCount, 1)
  }
}

extension IntegrityTests {
  func testCancellationAtCheckWriteAndValidationKeepsOldFile() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Cancel", rtl: false)
    try await store.create(book)
    for _ in 1...17 { _ = try await store.save(syntheticPhoto(), book: book, split: nil) }
    let entry = try await store.load()[0]
    let engine = Exporter { _ in
      XCTFail("plain export called OCR")
      return []
    }
    let old = try await engine.pdf(entry, store: store, searchable: false)
    let bytes = try Data(contentsOf: old)
    for stage in ["正在核对", "正在写入第 9 /", "正在校验第 17 /"] {
      let task = Task {
        try await engine.pdf(entry, store: store, searchable: false, dpi: 150) { message in
          if message.hasPrefix(stage) { withUnsafeCurrentTask { $0?.cancel() } }
        }
      }
      do {
        _ = try await task.value
        XCTFail("published after cancellation")
      } catch is CancellationError {}
      XCTAssertEqual(try Data(contentsOf: old), bytes)
      let files = try await store.exports(for: book.id)
      XCTAssertEqual(files.count, 1)
      XCTAssertFalse(
        try FileManager.default.contentsOfDirectory(atPath: root.path).contains {
          $0.hasPrefix(".export-work.")
        })
    }
    let reopened = Store(root: root)
    let again = try await reopened.load()[0]
    XCTAssertEqual(again.shots, entry.shots)
  }
}

extension IntegrityTests {
  func testLateCaptureAfterOpeningAnotherBookCannotReuseStalePDF() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let first = Book(title: "First", rtl: false)
    let second = Book(title: "Second", rtl: true)
    let bytes = try syntheticPhoto()
    for book in [first, second] {
      try await store.create(book)
      _ = try await store.save(bytes, book: book, split: nil)
    }
    let stale = try await store.load(only: first.id)[0]
    let old = try await Exporter.shared.pdf(stale, store: store, searchable: false)
    let original = try Data(contentsOf: old)
    let request = UUID()
    try await store.beginCapture(first.id, request: request)
    let other = try await store.load(only: second.id)[0]
    let otherResult = try await Exporter.shared.pdf(other, store: store, searchable: false)
    XCTAssertEqual(PDFDocument(url: otherResult)?.pageCount, 1)
    for beforeCommit in [true, false] {
      if !beforeCommit {
        let shot = try await store.save(
          bytes, book: first, split: nil, origin: .manual, request: request)
        XCTAssertEqual(shot.number, 2)
      }
      do {
        _ = try await Exporter.shared.pdf(stale, store: store, searchable: false)
        XCTFail("Stale one-page export was accepted")
      } catch is ScanError {}
      XCTAssertEqual(try Data(contentsOf: old), original)
    }
    let reopened = Store(root: root)
    let books = try await reopened.load()
    let saved = try XCTUnwrap(books.first { $0.id == first.id })
    let untouched = try XCTUnwrap(books.first { $0.id == second.id })
    XCTAssertTrue(saved.warnings.isEmpty)
    XCTAssertEqual(saved.shots.map(\.id), [stale.shots[0].id, request])
    XCTAssertEqual(untouched.shots, other.shots)
    let result = try await Exporter.shared.pdf(saved, store: reopened, searchable: false)
    XCTAssertEqual(PDFDocument(url: result)?.pageCount, 2)
    XCTAssertEqual(try Data(contentsOf: old), original)
  }
}

extension IntegrityTests {
  func testSplitCoverageAtEveryBoundary() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Coverage", rtl: false)
    try await store.create(book)
    let source = try syntheticPhoto()
    let shot = try await store.save(source, book: book, split: 0.45)
    let entry = try await store.load()[0]
    let old = try await Exporter.shared.pdf(entry, store: store, searchable: false)
    let oldBytes = try Data(contentsOf: old)
    let archive = try await store.backup(entry)
    let saved = try Data(contentsOf: archive)
    let path = store.original(shot).deletingLastPathComponent().appending(path: "shot.json")
    let original = try Data(contentsOf: path)
    let left = shot.pages[0], right = shot.pages[1]
    for pair in [
      [left, Page(id: right.id, start: 0.55, end: 1)],
      [left, Page(id: right.id, start: 0.35, end: 1)],
      [left, Page(id: left.id, start: 0.45, end: 1)],
      [Page(id: left.id, start: 0.1, end: 1)],
    ] {
      let bad = Shot(id: shot.id, book: book.id, number: 1, date: shot.date,
                     digest: shot.digest, pages: pair)
      var frozen = entry
      frozen.shots = [bad]
      try JSONEncoder().encode(bad).write(to: path)
      let reopened = try await store.load()[0]
      XCTAssertFalse(reopened.warnings.isEmpty)
      do { try await store.validate(frozen); XCTFail("invalid split validated") } catch {}
      for snapshot in [entry, frozen, reopened] {
        do {
          _ = try await Exporter.shared.pdf(snapshot, store: store, searchable: false)
          XCTFail("incomplete PDF returned")
        } catch {}
        do { _ = try await store.backup(snapshot); XCTFail("bad backup") } catch {}
      }
      XCTAssertEqual(try Data(contentsOf: old), oldBytes)
      XCTAssertEqual(try Data(contentsOf: archive), saved)
      XCTAssertEqual(try Data(contentsOf: store.original(shot)), source)
    }
    try original.write(to: path)
    let valid = try await store.load()[0]
    XCTAssertTrue(valid.warnings.isEmpty)
    let reused = try await Exporter.shared.pdf(valid, store: store, searchable: false)
    XCTAssertEqual(reused, old)
  }
}

extension IntegrityTests {
  func testRestoreChecksGeometryBeforeRebuildingPages() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(root: root)
    let book = Book(title: "Archive", rtl: true)
    try await store.create(book)
    let bytes = try syntheticPhoto()
    let frame = BookLayout(frame: CGRect(x: 0.12, y: 0.17, width: 0.7, height: 0.6),
                           manual: true)
    let first = try await store.save(bytes, book: book, split: nil, layout: frame)
    let removed = try await store.save(bytes, book: book, split: nil)
    let spread = try await store.save(bytes, book: book, split: 0.45)
    _ = try await store.save(bytes, book: book, split: nil, unsplit: true)
    try await store.permanentlyDelete(.shot(removed), from: store.load()[0])
    let original = try await store.load()[0]
    XCTAssertEqual(original.shots.map(\.number), [1, 3, 4])
    let url = try await store.backup(original)
    let data = try Data(contentsOf: url)
    let length = data[4..<8].reduce(0) { $0 * 256 + Int($1) }
    var manifest = try XCTUnwrap(
      JSONSerialization.jsonObject(with: data[8..<(8 + length)]) as? [String: Any])
    let shots = try XCTUnwrap(manifest["shots"] as? [[String: Any]])
    let pages = try XCTUnwrap(shots[1]["pages"] as? [[String: Any]])
    for fault in ["gap", "overlap", "duplicate", "crossShot", "owner", "reversed"] {
      var changed = shots
      var pair = pages
      switch fault {
      case "gap": pair[0]["start"] = 0.55
      case "overlap": pair[0]["start"] = 0.35
      case "duplicate": pair[0]["id"] = spread.pages[1].id.uuidString
      case "crossShot": pair[0]["id"] = first.pages[0].id.uuidString
      case "owner": changed[1]["book"] = UUID().uuidString
      default: pair.reverse()
      }
      changed[1]["pages"] = pair
      manifest["shots"] = changed
      let json = try JSONSerialization.data(withJSONObject: manifest)
      var n = UInt32(json.count).bigEndian
      var archive = Data(data.prefix(4))
      withUnsafeBytes(of: &n) { archive.append(contentsOf: $0) }
      archive.append(json)
      archive.append(contentsOf: SHA256.hash(data: json))
      archive.append(data.dropFirst(8 + length + 32))
      let damaged = root.appending(path: "bad.bookscan")
      try archive.write(to: damaged)
      do { try await store.restore(damaged); XCTFail(fault) }
      catch { XCTAssertTrue(error.localizedDescription.contains("第 3 拍"), fault) }
    }
    try await store.restore(url)
    let books = try await store.load()
    XCTAssertEqual(books.count, 2)
    let copy = try XCTUnwrap(books.first { $0.id != book.id })
    XCTAssertTrue(copy.warnings.isEmpty)
    XCTAssertEqual(copy.shots.map(\.digest), original.shots.map(\.digest))
    XCTAssertEqual(copy.shots[0].layout, frame)
    XCTAssertEqual(copy.shots[1].pages.map(\.start), [0.45, 0])
    XCTAssertNotNil(copy.shots[2].pendingSide)
    let pdf = try await Exporter.shared.pdf(copy, store: store, searchable: false, dpi: 72)
    let document = try XCTUnwrap(PDFDocument(url: pdf))
    XCTAssertEqual(document.pageCount, 4)
    XCTAssertEqual(document.page(at: 0)?.bounds(for: .mediaBox).size, CGSize(width: 280, height: 144))
    XCTAssertEqual(try Data(contentsOf: url), data)
  }
}
