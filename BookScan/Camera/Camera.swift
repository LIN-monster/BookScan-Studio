import AVFoundation
import AudioToolbox
import SwiftUI

struct Options: Equatable {
  var lens = Lens()
  var spread = true
  var fixed = false
  var manualFrame = CGRect(x: 0.04, y: 0.12, width: 0.92, height: 0.76)
  var line = Spine(top: 0.5, bottom: 0.5)
  var manualTurn: QuarterTurn?
  var fixedLayout: BookLayout {
    let layout = BookLayout(frame: manualFrame, spine: line, manual: true, turn: manualTurn)
    return spread ? layout : BookLayout(frame: layout.cameraFrame, spine: nil, manual: true)
  }
  var correction: SpreadCorrection?
  init(last: Shot? = nil, correction: SpreadCorrection? = nil) {
    if let correction {
      self.correction = correction
      fixed = true
      manualFrame = CGRect(x: 0, y: 0, width: 1, height: 1)
      line = Spine(top: correction.seam, bottom: correction.seam)
      return
    }
    guard let last, let layout = last.layout else { return }
    spread = layout.spine != nil
    fixed = layout.manual
    manualTurn = layout.turn
    manualFrame = layout.frame
    if let spine = layout.spine {
      line = spine
    } else {
      line = Spine(top: layout.frame.midX, bottom: layout.frame.midX)
    }
  }
  var sound = false
}
struct Feedback {
  var available: Capabilities?
  var status = "正在准备相机"
  var layout: BookLayout?
  var ratio: CGFloat = 0.75
  var count = 0
  var photos = 0
  var latest: Shot?
  var busy = false
  var finishing = false
  var canDismiss = false
  var active = false
  var denied = false
  var failed = false
  var savedMessage: String?
}
// All capture state belongs to queue. Only feedback is published on main.
final class Camera: NSObject, @unchecked Sendable, ObservableObject,
  AVCaptureVideoDataOutputSampleBufferDelegate, AVCapturePhotoCaptureDelegate
{
  let session = AVCaptureSession()
  private let queue = DispatchQueue(label: "bookscan.camera", qos: .userInitiated)
  private let photo = AVCapturePhotoOutput()
  private let video = AVCaptureVideoDataOutput()
  private var device: AVCaptureDevice?
  private var shutter = ManualShutter()
  private var options = Options()
  private var lastTime = 0.0
  private var current = Feedback()
  private var candidate: BookLayout?
  private var inferredTurn: QuarterTurn?
  private var orientationAttempts = 0
  private var running = false
  private var paused = false
  // Opt-in local acceptance run. Only durations and counts, no identifiers or image data.
  private var timing = CaptureTiming()
  private var pendingSettings: AVCapturePhotoSettings?
  private var request = UUID()
  private var capturedLayout: BookLayout?
  private var successUntil = 0.0
  private var resourceWarningUntil = 0.0
  private var pendingFullFrame = false
  private let book: Book
  @Published private(set) var feedback = Feedback()

  init(_ entry: LibraryEntry) {
    book = entry.book
    super.init()
    current.latest = entry.shots.last
    options = Options(last: entry.shots.last, correction: entry.book.correction)
    current.photos = entry.shots.count
    current.count = entry.count
    feedback = current
  }
  private func display(_ message: String) {
    current.status = shutter.finishing && shutter.busy ? shutter.status : message
    current.busy = shutter.busy
    current.finishing = shutter.finishing
    current.canDismiss = shutter.canDismiss
    current.failed = shutter.failed
    current.active =
      running && !paused && shutter.ready && device != nil && session.isRunning
      && !session.isInterrupted
    #if targetEnvironment(simulator)
      if SimulatorFixture.delayedCapture { current.active = running && !paused && shutter.ready }
    #endif
    if ProcessInfo.processInfo.systemUptime > successUntil || shutter.busy || !current.active {
      current.savedMessage = nil
    }
    let snapshot = current
    DispatchQueue.main.async { self.feedback = snapshot }
  }
  func start() {
    queue.async {
      self.running = true
      #if targetEnvironment(simulator)
        if SimulatorFixture.delayedCapture {
          self.display(self.shutter.status)
          return
        }
      #endif
      switch AVCaptureDevice.authorizationStatus(for: .video) {
      case .authorized:
        self.current.denied = false
        self.open()
      case .notDetermined:
        AVCaptureDevice.requestAccess(for: .video) { ok in
          self.queue.async {
            guard self.running else { return }
            if ok { self.open() } else { self.denied() }
          }
        }
      default: self.denied()
      }
    }
  }
  private func denied() {
    current.denied = true
    running = false
    display("请在系统设置中允许使用相机")
  }
  private func configure() throws {
    guard
      let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    else { throw ScanError("没有可用的后置主摄像头") }
    let input = try AVCaptureDeviceInput(device: camera)
    session.beginConfiguration()
    defer { session.commitConfiguration() }
    session.sessionPreset = .photo
    guard session.canAddInput(input) else { throw ScanError("无法连接相机") }
    session.addInput(input)
    guard session.canAddOutput(photo) else {
      session.removeInput(input)
      throw ScanError("无法启用照片输出")
    }
    session.addOutput(photo)
    guard session.canAddOutput(video) else {
      session.removeOutput(photo)
      session.removeInput(input)
      throw ScanError("无法启用视频分析")
    }
    session.addOutput(video)
    video.alwaysDiscardsLateVideoFrames = true
    video.videoSettings = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    ]
    video.setSampleBufferDelegate(self, queue: queue)
    for output in [photo as AVCaptureOutput, video] {
      if let c = output.connection(with: .video), c.isVideoRotationAngleSupported(90) {
        c.videoRotationAngle = 90
      }
    }
    if let maxSize = camera.activeFormat.supportedMaxPhotoDimensions.max(by: {
      $0.width * $0.height < $1.width * $1.height
    }) {
      photo.maxPhotoDimensions = maxSize
    }
    photo.maxPhotoQualityPrioritization = .quality
    current.available = Capabilities(camera)
    device = camera
  }
  private func open() {
    do {
      if device == nil { try configure() }
      guard !shutter.failed else { return }
      if !session.isRunning { session.startRunning() }
      display(session.isRunning ? shutter.status : "相机启动失败")
    } catch {
      running = false
      display(error.localizedDescription)
    }
  }
  func interrupt() {
    queue.async {
      if !self.shutter.failed {
        self.candidate = nil
        self.display("相机中断，等待恢复")
      }
    }
  }
  func stop() {
    queue.async {
      self.running = false
      self.candidate = nil
      self.session.stopRunning()
      self.display("相机已停止")
    }
  }
  func change(_ value: Options, paused: Bool) {
    queue.async {
      if let device = self.device, self.options.lens != value.lens {
        do { try value.lens.apply(to: device) } catch {
          self.paused = true
          self.display(error.localizedDescription)
          return
        }
      }
      if self.options != value {
        self.candidate = nil
        self.current.layout = nil
      }
      self.options = value
      self.paused = paused
      guard !self.shutter.failed else { return }
      self.candidate = nil
      self.display(paused ? "已暂停" : self.shutter.status)
    }
  }
  private func checkResources() throws {
    guard ProcessInfo.processInfo.thermalState != .critical else { throw ScanError("设备过热，等待降温") }
    let space = try URL.applicationSupportDirectory.resourceValues(forKeys: [
      .volumeAvailableCapacityKey
    ])
    guard let bytes = space.volumeAvailableCapacity else { throw ScanError("无法检查剩余空间") }
    guard bytes > 200_000_000 else { throw ScanError("剩余空间不足，已停拍") }
  }
  // Serialize dismissal with the tap, even before main receives the busy snapshot.
  func finish(acknowledgingFailure: Bool) {
    queue.async {
      self.shutter.finish(acknowledgingFailure: acknowledgingFailure)
      self.display(self.current.status)
    }
  }
  func manual() {
    let tap = ProcessInfo.processInfo.systemUptime
    queue.async {
      var accepted = false
      defer { if !accepted { self.timing.reject() } }
      guard self.shutter.ready else { return }
      #if targetEnvironment(simulator)
        if SimulatorFixture.delayedCapture {
          guard self.running, !self.paused, self.shutter.press(1) else { return }
          accepted = true
          let token = UUID()
          self.request = token
          self.display(self.shutter.status)
          Task {
            do {
              try await Store.shared.beginCapture(self.book.id, request: token)
              let data = await SimulatorFixture.captureData()
              self.queue.async { self.receivePhoto(1, data: data, error: nil) }
            } catch { self.queue.async { self.fail(error.localizedDescription) } }
          }
          return
        }
      #endif
      guard self.running, self.session.isRunning, !self.session.isInterrupted,
        self.photo.connection(with: .video)?.isActive == true
      else {
        self.display("相机尚未就绪，请等预览出现")
        return
      }
      guard !self.paused else {
        self.display("请先继续扫描")
        return
      }
      do { try self.checkResources() } catch {
        self.resourceWarningUntil = ProcessInfo.processInfo.systemUptime + 3
        self.current.savedMessage = nil
        self.display(error.localizedDescription)
        return
      }
      self.resourceWarningUntil = 0
      let now = ProcessInfo.processInfo.systemUptime
      let fixed = self.options.fixedLayout
      let layout = BookLayout.forManualShutter(
        self.options.fixed ? fixed : self.candidate, spread: self.options.spread,
        fresh: now - self.lastTime <= 1)
      let settings = AVCapturePhotoSettings()
      settings.maxPhotoDimensions = self.photo.maxPhotoDimensions
      settings.photoQualityPrioritization = .quality
      guard self.shutter.press(settings.uniqueID) else { return }
      accepted = true
      self.timing.begin(tap)
      self.capturedLayout = layout
      self.pendingFullFrame = self.options.spread && layout == nil
      self.display(self.shutter.status)
      let request = UUID()
      self.request = request
      self.pendingSettings = settings
      Task {
        do {
          try await Store.shared.beginCapture(self.book.id, request: request)
          self.queue.async {
            guard let settings = self.pendingSettings, self.request == request else { return }
            self.pendingSettings = nil
            guard self.running, self.session.isRunning, !self.session.isInterrupted else {
              self.fail("相机中断，请补拍")
              return
            }
            self.timing.sent = ProcessInfo.processInfo.systemUptime
            self.photo.capturePhoto(with: settings, delegate: self)
          }
        } catch { self.queue.async { self.fail(error.localizedDescription) } }
      }
    }
  }
  func captureOutput(
    _ output: AVCaptureOutput, didOutput frame: CMSampleBuffer, from connection: AVCaptureConnection
  ) {
    let now = ProcessInfo.processInfo.systemUptime
    let thermal = ProcessInfo.processInfo.thermalState
    guard running, !session.isInterrupted, !paused, shutter.ready,
      now - lastTime > (thermal == .serious ? 0.5 : 0.22),
      let buffer = CMSampleBufferGetImageBuffer(frame)
    else { return }
    lastTime = now
    current.ratio = CGFloat(CVPixelBufferGetWidth(buffer)) / CGFloat(CVPixelBufferGetHeight(buffer))
    // Preview analysis can suggest a crop but has no capture path.
    if !options.fixed && thermal != .critical {
      do {
        let analysis = try Analysis.read(buffer, spread: options.spread)
        var detected = analysis.layout
        if let layout = detected, layout.turn != nil {
          if inferredTurn == nil, orientationAttempts < 2 {
            orientationAttempts += 1
            inferredTurn = try ReadingDirection.infer(analysis.preview)
          }
          detected = layout.reading(inferredTurn ?? .left)
        }
        candidate = detected
      } catch {
        // The shutter remains usable with the uncropped original.
        candidate = nil
      }
      current.layout = candidate
    } else {
      candidate = nil
    }
    if now >= resourceWarningUntil { display(shutter.status) }
  }
  func photoOutput(
    _ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?
  ) {
    let callback = ProcessInfo.processInfo.systemUptime
    let id = photo.resolvedSettings.uniqueID
    let data = photo.fileDataRepresentation()
    queue.async { self.receivePhoto(id, data: data, error: error, callback: callback) }
  }
  private func receivePhoto(
    _ id: Int64, data: Data?, error: Error?, callback: Double = ProcessInfo.processInfo.systemUptime
  ) {
    guard self.shutter.receive(id) else { return }
    guard let data, error == nil else {
      self.fail(error?.localizedDescription ?? "无图像数据")
      return
    }
    self.display(self.shutter.status)
    let layout = self.capturedLayout
    let unsplit = self.pendingFullFrame
    let request = self.request
    Task {
      do {
        #if targetEnvironment(simulator)
          if SimulatorFixture.delayedCapture { try await Task.sleep(for: .seconds(4)) }
        #endif
        let saving = ProcessInfo.processInfo.systemUptime
        let shot = try await Store.shared.save(
          data, book: self.book, split: layout?.spine?.middle,
          layout: layout, origin: .manual, unsplit: unsplit, request: request)
        let saved = ProcessInfo.processInfo.systemUptime
        self.queue.async {
          guard self.shutter.commit(id) else { return }
          self.current.latest = shot
          self.candidate = nil
          self.current.photos += 1
          self.current.count += shot.pages.count
          self.current.savedMessage =
            unsplit ? "已保存整张原图 · 待分割" : "已保存 1 张原图 · \(shot.pages.count) 页"
          self.successUntil = ProcessInfo.processInfo.systemUptime + 1.5
          self.display(self.paused ? "已暂停" : self.shutter.status)
          self.timing.finish(callback, saving, saved, ready: self.current.active)
          let sound = self.options.sound
          DispatchQueue.main.async {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if sound { AudioServicesPlaySystemSound(1057) }
          }
        }
      } catch { self.queue.async { self.fail(error.localizedDescription) } }
    }
  }
  func photoOutput(
    _ output: AVCapturePhotoOutput,
    didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?
  ) {
    if let error {
      let id = resolvedSettings.uniqueID
      queue.async { if self.shutter.isCapturing(id) { self.fail(error.localizedDescription) } }
    }
  }
  private func fail(_ reason: String) {
    pendingSettings = nil
    timing.fail()
    shutter.fail()
    display("第 \(current.photos+1) 张保存未确认，请返回检查。\(reason)")
  }
}

private struct CaptureTiming {
  private static let enabled = ProcessInfo.processInfo.arguments.contains("-bookscanTiming10")
  private static var completed = 0  // Access only on writer.
  private static let writer = DispatchQueue(label: "bookscan.local-timing", qos: .utility)
  private var tap = 0.0
  private var accepted = 0.0
  var sent = 0.0
  private var attempts = 0
  private var live = false
  mutating func begin(_ time: Double) {
    guard Self.enabled, attempts < 10 else { return }
    tap = time
    accepted = ProcessInfo.processInfo.systemUptime
    attempts += 1
    live = true
  }
  func reject() { if Self.enabled && attempts < 10 { Self.write("reject") } }
  mutating func fail() {
    if live {
      live = false
      Self.write("failed")
    }
  }
  mutating func finish(_ callback: Double, _ saving: Double, _ saved: Double, ready: Bool) {
    guard live else { return }
    live = false
    let now = ProcessInfo.processInfo.systemUptime
    let times = [
      accepted - tap, sent - accepted, callback - sent, saved - saving, saved - accepted,
      ready ? now - accepted : -1,
    ]
    Self.write(times.map { String(Int(($0 * 1000).rounded())) }.joined(separator: " "))
  }
  private static func write(_ line: String) {
    writer.async {
      guard completed < 10 else { return }
      if line != "reject" { completed += 1 }
      let file = URL.temporaryDirectory.appending(path: "bookscan-timing10.log")
      let data = Data((line + "\n").utf8)
      if let handle = try? FileHandle(forWritingTo: file) {
        defer { try? handle.close() }
        do {
          try handle.seekToEnd()
          try handle.write(contentsOf: data)
        } catch { return }
      } else {
        try? data.write(to: file, options: .withoutOverwriting)
      }
    }
  }
}
