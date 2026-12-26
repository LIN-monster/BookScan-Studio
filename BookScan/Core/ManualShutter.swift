struct ManualShutter {
  private enum Phase: Equatable {
    case ready
    case capturing(Int64)
    case saving(Int64)
    case failed
  }
  private var phase = Phase.ready
  private(set) var finishing = false
  var ready: Bool { phase == .ready && !finishing }
  var canDismiss: Bool { finishing && !busy }
  mutating func finish(acknowledgingFailure: Bool) {
    if !failed || acknowledgingFailure { finishing = true }
  }
  var failed: Bool { phase == .failed }
  var busy: Bool { phase != .ready && !failed }
  var status: String {
    switch phase {
    case .ready: return "手动拍摄 · 按快门拍照"
    case .capturing: return finishing ? "拍摄中，待保存 1 张" : "拍摄中"
    case .saving: return finishing ? "正在保存 1 张，保存后返回" : "正在保存"
    case .failed: return "保存未确认，请返回书库检查"
    }
  }
  func isCapturing(_ id: Int64) -> Bool { phase == .capturing(id) }
  mutating func press(_ id: Int64) -> Bool {
    guard ready else { return false }
    phase = .capturing(id)
    return true
  }
  mutating func receive(_ id: Int64) -> Bool {
    guard isCapturing(id) else { return false }
    phase = .saving(id)
    return true
  }
  mutating func commit(_ id: Int64) -> Bool {
    guard phase == .saving(id) else { return false }
    phase = .ready
    return true
  }
  mutating func fail() {
    finishing = false
    phase = .failed
  }
}
