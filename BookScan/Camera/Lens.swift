import AVFoundation
import SwiftUI

struct Lens: Equatable {
  enum Focus: String {
    case auto = "自动"
    case lock = "锁定"
    case manual = "手动"
  }
  var focus = Focus.auto
  var position: Float = 0.5
  var bias: Float = 0
  var exposureLock = false
  var whiteLock = false

  func apply(to camera: AVCaptureDevice) throws {
    try camera.lockForConfiguration()
    defer { camera.unlockForConfiguration() }
    if focus == .manual && camera.isLockingFocusWithCustomLensPositionSupported {
      camera.setFocusModeLocked(lensPosition: position, completionHandler: nil)
    } else {
      let mode: AVCaptureDevice.FocusMode = focus == .auto ? .continuousAutoFocus : .locked
      if camera.isFocusModeSupported(mode) { camera.focusMode = mode }
    }
    let exposure: AVCaptureDevice.ExposureMode = exposureLock ? .locked : .continuousAutoExposure
    if camera.isExposureModeSupported(exposure) { camera.exposureMode = exposure }
    let value = min(camera.maxExposureTargetBias, max(camera.minExposureTargetBias, bias))
    if camera.exposureTargetBias != value {
      camera.setExposureTargetBias(value, completionHandler: nil)
    }
    let white: AVCaptureDevice.WhiteBalanceMode = whiteLock ? .locked : .continuousAutoWhiteBalance
    if camera.isWhiteBalanceModeSupported(white) { camera.whiteBalanceMode = white }
  }
}

struct Capabilities {
  let lock: Bool
  let manual: Bool
  let exposure: Bool
  let white: Bool
  let bias: ClosedRange<Float>
  init(_ device: AVCaptureDevice) {
    lock = device.isFocusModeSupported(.locked) && device.isFocusModeSupported(.continuousAutoFocus)
    manual = lock && device.isLockingFocusWithCustomLensPositionSupported
    exposure =
      device.isExposureModeSupported(.locked)
      && device.isExposureModeSupported(.continuousAutoExposure)
    white =
      device.isWhiteBalanceModeSupported(.locked)
      && device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance)
    bias = device.minExposureTargetBias...device.maxExposureTargetBias
  }
}

struct LensControls: View {
  let available: Capabilities
  @Binding var lens: Lens
  var body: some View {
    Section("主摄像头") {
      if available.lock {
        Picker("对焦", selection: $lens.focus) {
          Text("自动").tag(Lens.Focus.auto)
          Text("锁定").tag(Lens.Focus.lock)
          if available.manual { Text("手动").tag(Lens.Focus.manual) }
        }
        if lens.focus == .manual { Slider(value: $lens.position, in: 0...1) }
      }
      if available.exposure { Toggle("锁定曝光", isOn: $lens.exposureLock) }
      if available.bias.lowerBound < available.bias.upperBound {
        Text("曝光补偿 \(lens.bias,specifier:"%.1f") EV")
        Slider(value: $lens.bias, in: available.bias)
      }
      if available.white { Toggle("锁定白平衡", isOn: $lens.whiteLock) }
    }
  }
}
