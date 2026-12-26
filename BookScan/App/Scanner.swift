import AVFoundation
import SwiftUI

private final class Viewfinder: UIView {
  override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
}
private struct Preview: UIViewRepresentable {
  let camera: Camera
  func makeUIView(context: Context) -> Viewfinder { Viewfinder() }
  func updateUIView(_ view: Viewfinder, context: Context) {
    guard let layer = view.layer as? AVCaptureVideoPreviewLayer, layer.session !== camera.session
    else { return }
    layer.session = camera.session
    layer.videoGravity = .resizeAspect
    if let connection = layer.connection, connection.isVideoRotationAngleSupported(90) {
      connection.videoRotationAngle = 90
    }
  }
}

struct Scanner: View {
  @Environment(\.dismiss) var dismiss
  @Environment(\.scenePhase) var phase
  @StateObject private var camera: Camera
  @State private var options = Options()
  @State private var paused = false
  @State private var settings = false
  @State private var editing = false
  init(entry: LibraryEntry) {
    _camera = StateObject(wrappedValue: Camera(entry))
    _options = State(
      initialValue: Options(last: entry.shots.last, correction: entry.book.correction))
  }
  var body: some View {
    let info = camera.feedback
    VStack(spacing: 12) {
      HStack {
        Button {
          camera.finish(acknowledgingFailure: info.failed)
        } label: {
          Text("完成").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        Spacer()
        Label("已保存 \(info.photos) 张", systemImage: "checkmark.circle.fill")
          .foregroundStyle(.mint).fixedSize(horizontal: false, vertical: true)
        Spacer()
        Button {
          settings = true
        } label: {
          Label("参数", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
      }.padding(.horizontal)
      Preview(camera: camera).aspectRatio(info.ratio, contentMode: .fit).layoutPriority(-1)
        .overlay {
          if let correction = options.correction {
            if options.spread {
              GeometryReader { proxy in
                let size = proxy.size
                if correction.horizontal {
                  Rectangle().fill(.yellow).frame(height: 2).position(
                    x: size.width / 2, y: size.height * correction.cameraSeam)
                } else {
                  Rectangle().fill(.yellow).frame(width: 2).position(
                    x: size.width * correction.cameraSeam, y: size.height / 2)
                }
              }
            }
          } else {
            FrameGuide(options: $options, live: info.layout, editing: editing)
          }
        }
      if editing {
        if options.spread {
          Picker("入镜方向", selection: $options.manualTurn) {
            Text("竖书脊").tag(nil as QuarterTurn?)
            Text("横书脊 · 左转").tag(Optional(QuarterTurn.left))
            Text("横书脊 · 右转").tag(Optional(QuarterTurn.right))
          }.pickerStyle(.segmented).padding(.horizontal)
        }
        Text("拖动绿色角点调整范围，黄色端点调整书脊").font(.subheadline)
        HStack {
          Button("自动识别边界") {
            options.fixed = false
            editing = false
          }
          Spacer()
          Button("确认范围") { editing = false }.buttonStyle(.borderedProminent).tint(.teal)
        }.padding(.horizontal)
      } else {
        HStack(spacing: 12) {
          if let shot = info.latest {
            Thumb(shot: shot, page: nil, limit: 144, correction: options.correction)
              .frame(width: 50, height: 48).accessibilityLabel("最近保存的原图")
          }
          VStack(spacing: 4) {
            Text(info.savedMessage ?? info.status).font(.headline).multilineTextAlignment(.center)
              .fixedSize(horizontal: false, vertical: true).foregroundStyle(
                info.savedMessage == nil ? Color.white : Color.mint)
            Text(options.spread ? "双页 · 分割不确定时保存整图" : "单页 · 每拍一页").font(.caption).fixedSize(
              horizontal: false, vertical: true
            ).foregroundStyle(
              .secondary)
          }
        }
        if info.denied {
          Button("打开系统设置") {
            UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
          }
        }
        if options.correction != nil {
          Text("已固定书脊 · 返回书籍可调整旋转与分割").font(.caption).foregroundStyle(.mint)
        } else {
          Button {
            if let layout = info.layout, !options.fixed, layout.valid {
              options.manualTurn = layout.turn
              options.manualFrame = layout.frame
              options.line =
                layout.spine ?? Spine(top: layout.frame.midX, bottom: layout.frame.midX)
            }
            editing = true
            options.fixed = true
          } label: {
            Text(options.fixed ? "调整固定范围" : "手动校准").frame(minWidth: 100, minHeight: 44)
              .contentShape(Rectangle())
          }.font(.subheadline).foregroundStyle(.mint)
        }
      }
      HStack {
        Button {
          options.spread.toggle()
        } label: {
          Text(options.spread ? "双页" : "单页").frame(minWidth: 56, minHeight: 44).contentShape(
            Rectangle())
        }.buttonStyle(.bordered)
        Spacer()
        Button {
          camera.manual()
        } label: {
          ZStack {
            Circle().fill(info.active ? Color.white : Color.gray).frame(width: 60, height: 60)
            if info.busy {
              ProgressView().tint(.white)
            } else {
              Image(systemName: info.active ? "camera.fill" : "camera").foregroundStyle(.black)
            }
          }.padding(5).overlay(Circle().stroke(.white, lineWidth: 3))
        }.disabled(!info.active || info.busy).accessibilityLabel("手动拍摄")
        Spacer()
        Button {
          paused.toggle()
        } label: {
          Text(paused ? "继续" : "暂停").frame(minWidth: 56, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.bordered)
      }.padding(.horizontal).padding(.bottom, 6).disabled(editing)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.black).preferredColorScheme(.dark).tint(.white)
    .disabled(info.finishing)
    .onChange(of: info.canDismiss) { _, done in if done { dismiss() } }
    .interactiveDismissDisabled()
    .sheet(isPresented: $settings) {
      NavigationStack {
        Form {
          Text("手动拍摄 · 每按一次快门保存一张原图")
          Toggle("双页扫描", isOn: $options.spread)

          if let available = info.available {
            LensControls(available: available, lens: $options.lens)
          }
          Toggle("保存提示音", isOn: $options.sound)
        }.navigationTitle("拍摄参数").toolbar { Button("完成") { settings = false } }
      }.presentationDetents([.medium, .large])
    }
    .onChange(of: options) { _, _ in apply() }
    .onChange(of: editing) { _, _ in apply() }
    .onChange(of: paused) { _, _ in apply() }
    .onChange(of: settings) { _, _ in apply() }
    .onReceive(
      NotificationCenter.default.publisher(
        for: AVCaptureSession.wasInterruptedNotification, object: camera.session)
    ) { _ in camera.interrupt() }
    .onAppear {
      UIApplication.shared.isIdleTimerDisabled = true
      camera.start()
    }
    .onDisappear {
      UIApplication.shared.isIdleTimerDisabled = false
      camera.stop()
    }
    .onChange(of: phase) { _, p in if p == .active { camera.start() } else { camera.stop() } }
    .onReceive(
      NotificationCenter.default.publisher(
        for: AVCaptureSession.interruptionEndedNotification, object: camera.session)
    ) { _ in
      if phase == .active { camera.start() }
    }
  }
  private func apply() { camera.change(options, paused: paused || settings || editing) }
}
