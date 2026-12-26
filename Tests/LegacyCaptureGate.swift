// Historical replay fixture. Not part of the iPhone application.
@testable import ScanCore
import Foundation

struct Sample {
  let pixels: [UInt8]
  let time: Double
  var blocked: String?
  func distance(_ other: Sample) -> Double { difference(other).mean }

  // A moving paragraph can contribute almost nothing to the full-frame average.
  func difference(_ other: Sample) -> (mean: Double, localMotion: Bool) {
    guard pixels.count == other.pixels.count, !pixels.isEmpty else { return (255, true) }
    // Reject uniform brightness shifts caused by auto exposure or a passing shadow.
    var bias = 0
    for i in pixels.indices { bias += Int(pixels[i]) - Int(other.pixels[i]) }
    bias /= pixels.count
    var sum = 0
    var large = 0
    for i in pixels.indices {
      let diff = abs(Int(pixels[i]) - Int(other.pixels[i]) - bias)
      sum += diff
      if diff > 24 { large += 1 }
    }
    return (Double(sum) / Double(pixels.count), large > max(12, pixels.count / 250))
  }

}

struct CaptureGate {
  enum State: String {
    case searching = "请完整放入书页"
    case steady = "等待稳定"
    case shooting = "拍摄中"
    case writing = "正在保存"
    case turn = "已保存，请翻页"
    case verify = "请核对上次拍摄，手动拍首张后继续自动扫描"
    case paused = "已暂停"
    case error = "保存未确认"
    case interrupted = "相机中断"
  }
  private(set) var state = State.searching
  private var saved: Sample?, anchor: Sample?, last: Sample?, pending: Sample?
  private var lastMotion: Double?
  private var savedDetail = [PageSignature.Contrast]()
  var pendingSignature: PageSignature? { pending.flatMap { PageSignature(Data($0.pixels)) } }

  private var requiresManual = false
  init(resuming signature: PageSignature? = nil, requiresManual: Bool = false) {
    self.requiresManual = requiresManual
    if requiresManual { state = .verify }
    if let signature {
      let pixels = Array(signature.data)
      saved = Sample(pixels: pixels, time: 0)
      savedDetail = PageSignature.detail(pixels)
      state = .turn
    }
  }
  var delay = 0.8
  var change = 9.0
  var busy: Bool { state == .shooting || state == .writing }

  mutating func suspend(_ reason: State) {
    anchor = nil
    lastMotion = nil
    last = nil
    if !busy { state = reason }
  }
  var stabilityProgress: Double {
    guard state == .steady, let last, let anchor, delay > 0 else { return 0 }
    return min(1, max(0, (last.time - anchor.time) / delay))
  }
  var acceptsManual: Bool {
    !busy && state != .paused && state != .interrupted && state != .error
  }

  // Quality and page detection veto automatic triggers only. Camera rechecks
  // device readiness and resources before accepting a manual shutter press.
  mutating func manual(at time: Double? = nil) -> Bool {
    guard acceptsManual else { return false }
    if let time, let last, time - last.time > 1 || time < last.time {
      pending = nil
    } else {
      pending = last
    }
    state = .shooting
    return true
  }
  mutating func observe(_ s: Sample, automatic: Bool = true) -> Bool {
    guard !busy, state != .paused, state != .interrupted, state != .error else { return false }
    defer { last = s }
    let delta = saved.map { s.distance($0) }
    if let delta, delta > change * 1.45, let last, s.distance(last) > change {
      lastMotion = s.time
    }
    guard s.blocked == nil else {
      anchor = nil
      state = .searching
      return false
    }
    if requiresManual {
      state = .verify
      return false
    }
    if let delta, delta < 0.25 {
      anchor = nil
      state = .turn
      return false
    }
    state = .steady
    guard automatic else {
      anchor = nil
      return false
    }
    guard let a = anchor, let last, s.time > last.time, s.time - last.time < 0.6 else {
      anchor = s
      return false
    }
    let step = s.difference(last)
    let drift = s.difference(a)
    guard step.mean < 3, drift.mean < 4, !step.localMotion, !drift.localMotion else {
      anchor = s
      return false
    }
    guard s.time - a.time >= delay else { return false }
    if let delta {
      let recent = lastMotion.map { s.time - $0 < 3 + delay } ?? false
      let changed: Bool
      if savedDetail.isEmpty {
        changed = delta >= change && (recent || delta > change * 1.45)
      } else {
        let detail = PageSignature.detail(s.pixels)
        changed = PageSignature.changed(
          detail, savedDetail, sensitivity: change, recentTurn: recent)
      }
      guard changed else {
        state = .turn
        return false
      }
    }
    state = .shooting
    pending = s
    return true
  }
  mutating func writing() { if state == .shooting { state = .writing } }
  mutating func finish(success: Bool) {
    guard busy else { return }
    if success && state == .writing {
      requiresManual = pending == nil
      saved = pending
      savedDetail = saved.map { PageSignature.detail($0.pixels) } ?? []
      lastMotion = nil
      state = .turn
    } else {
      state = .error
    }
    pending = nil
    anchor = nil
    last = nil
  }
}
