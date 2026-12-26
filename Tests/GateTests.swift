import XCTest

@testable import ScanCore

final class GateTests: XCTestCase {
  func testTurnAndCommit() {
    var gate = CaptureGate()
    var triggers = [Int]()
    for i in 0..<60 {
      let value: UInt8 = i == 18 || i == 30 ? 50 : i < 31 ? 180 : 160
      let s = Sample(
        pixels: [value, 255 - value], time: Double(i) / 5, blocked: i == 32 ? "手" : nil)
      if gate.observe(s) {
        triggers.append(i)
        XCTAssertFalse(gate.observe(s))
        gate.writing()
        XCTAssertFalse(gate.manual())
        gate.finish(success: true)
      }
    }
    XCTAssertEqual(triggers, [4, 37])
  }
  func testLightDriftAndPause() {
    var gate = CaptureGate()
    for i in 0..<30 {
      let delta = i < 7 ? 0 : 40
      let s = Sample(pixels: [UInt8(180 - delta), UInt8(90 - delta)], time: Double(i) / 5)
      if i == 8 { gate.suspend(.paused) }
      if i == 12 { gate.suspend(.searching) }
      XCTAssertEqual(gate.observe(s), i == 4)
      if i == 4 {
        gate.writing()
        gate.finish(success: true)
      }
    }
  }
  func testFailureStops() {
    var g = CaptureGate()
    let s = Sample(pixels: [90], time: 0)
    XCTAssertFalse(g.observe(s))
    XCTAssertTrue(g.manual())
    g.writing()
    g.finish(success: false)
    XCTAssertFalse(g.observe(s))
    XCTAssertEqual(g.state, .error)
  }
  func testOffCenter() {
    var s = Sample(pixels: Array(repeating: 180, count: 8000), time: 0)
    XCTAssertNil(
      SpineDetector.fit(s.pixels, width: 100, frame: CGRect(x: 0, y: 0, width: 1, height: 1))?
        .middle)
    s = Sample(pixels: s.pixels.enumerated().map { $0.offset % 100 == 39 ? 50 : 180 }, time: 0)
    XCTAssertEqual(
      SpineDetector.fit(s.pixels, width: 100, frame: CGRect(x: 0, y: 0, width: 1, height: 1))?
        .middle, 0.39)
  }
}

extension GateTests {
  func testShutterWorksWhenAutomaticDetectionFails() {
    var gate = CaptureGate()
    let blocked = Sample(pixels: Array(repeating: 145, count: 19200), time: 1, blocked: "书脊不清晰")
    XCTAssertFalse(gate.observe(blocked))
    XCTAssertTrue(gate.manual(at: 1.1))
    XCTAssertNotNil(gate.pendingSignature)
    XCTAssertFalse(gate.manual(at: 1.2))
    gate.writing()
    XCTAssertFalse(gate.manual(at: 1.3))
    gate.finish(success: true)
    XCTAssertEqual(gate.state, .turn)
    for reason in [CaptureGate.State.paused, .interrupted, .error] {
      gate.suspend(reason)
      XCTAssertFalse(gate.manual(at: 1.4))
    }
  }

  func testManualWithoutAnalysisNeverReusesOldFrame() {
    var gate = CaptureGate()
    let frame = Sample(pixels: Array(repeating: 145, count: 19200), time: 0)
    XCTAssertFalse(gate.observe(frame))
    XCTAssertTrue(gate.manual(at: 2.5))
    XCTAssertNil(gate.pendingSignature)
    gate.writing()
    gate.finish(success: true)
    for i in 4...14 {
      XCTAssertFalse(gate.observe(Sample(pixels: frame.pixels, time: Double(i) / 3)))
    }
    XCTAssertEqual(gate.state, .verify)
    XCTAssertTrue(gate.manual(at: 4.8))
    XCTAssertNotNil(gate.pendingSignature)
  }
  func testManualFullFrameFallback() {
    var area = BookLayout(frame: CGRect(x: 0.2, y: 0.1, width: 0.7, height: 0.8), manual: false)
    XCTAssertNil(BookLayout.forManualShutter(area, spread: true, fresh: true))
    XCTAssertNil(BookLayout.forManualShutter(nil, spread: true, fresh: false))
    area.spine = Spine(top: 0.4, bottom: 0.5)
    XCTAssertEqual(BookLayout.forManualShutter(area, spread: true, fresh: true)?.frame,
      CGRect(x: 0, y: 0, width: 1, height: 1))
    XCTAssertNil(BookLayout.forManualShutter(area, spread: true, fresh: false))
    area.manual = true
    XCTAssertEqual(BookLayout.forManualShutter(area, spread: true, fresh: false), area)
  }
}

extension GateTests {
  func testDisplayedWaitIsMeasuredAndResetsOnMotion() {
    var gate = CaptureGate()
    for i in 0...2 {
      XCTAssertFalse(gate.observe(Sample(pixels: [30, 80], time: Double(i) / 5)))
    }
    XCTAssertEqual(gate.stabilityProgress, 0.5, accuracy: 0.001)
    XCTAssertFalse(gate.observe(Sample(pixels: [80, 30], time: 0.6)))
    XCTAssertEqual(gate.stabilityProgress, 0)
  }
}
