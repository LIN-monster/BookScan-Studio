import SwiftUI

private actor Loader {
  static let shared = Loader()
  func estimate(_ shot: Shot, rotation: SpreadCorrection.Rotation) throws -> Double? {
    let image = try read(shot, nil, 1200, SpreadCorrection(rotation: rotation))
    return try SpreadAxis.suggestedSeam(image)
  }
  func read(_ s: Shot, _ page: Page?, _ limit: Int, _ correction: SpreadCorrection?) throws
    -> CGImage
  {
    try Task.checkCancellation()
    return try Imaging.render(
      Store.shared.original(s), shot: s, page: page, limit: limit, correction: correction)
  }
}
private struct LoadKey: Equatable {
  let id: UUID
  let correction: SpreadCorrection?
}
struct Thumb: View {
  let shot: Shot
  let page: Page?
  let limit: Int
  var correction: SpreadCorrection? = nil
  @State private var image: CGImage?
  @State private var issue: String?
  var body: some View {
    Group {
      if let image {
        Image(decorative: image, scale: 1).resizable().scaledToFit()
      } else if let issue {
        Text(issue).foregroundStyle(.red)
      } else {
        ProgressView()
      }
    }.onDisappear { image = nil }.task(id: LoadKey(id: page?.id ?? shot.id, correction: correction))
    {
      image = nil
      issue = nil
      do {
        let loaded = try await Loader.shared.read(shot, page, limit, correction)
        try Task.checkCancellation()
        image = loaded
      } catch is CancellationError {
        return
      } catch { issue = error.localizedDescription }
    }
  }
}

struct Gallery: View {
  let entry: LibraryEntry
  @ScaledMetric(relativeTo: .caption) private var tileWidth: CGFloat = 104
  let remove: (Shot) -> Void
  @State private var deleting: Shot?
  @Binding var originals: Bool
  var body: some View {
    if !entry.shots.isEmpty {
      Picker("查看内容", selection: $originals) {
        Text("书页 · \(entry.count)").tag(false)
        Text("原图 · \(entry.shots.count)").tag(true)
      }.pickerStyle(.segmented).padding(.horizontal)
    }
    ScrollViewReader { reader in
      ScrollView {
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: originals ? max(150, tileWidth) : tileWidth))],
          spacing: 16
        ) {
          ForEach(entry.shots) { shot in
            if originals {
              tile(shot, nil)
            } else {
              ForEach(entry.pages(shot)) { page in tile(shot, page) }
            }
          }
        }.padding()
        Color.clear.frame(height: 1).id("latestPhoto")
      }.onChange(of: entry.shots.count) { previous, count in
        if count > previous { reader.scrollTo("latestPhoto", anchor: .bottom) }
      }
    }.modifier(ShotConfirmation(shot: $deleting, remove: remove)).overlay {
      if entry.count == 0 { ContentUnavailableView("还没有书页", systemImage: "doc.viewfinder") }
    }
  }
  func tile(_ shot: Shot, _ page: Page?) -> some View {
    NavigationLink {
      PhotoInspection(shot: shot, initial: page, remove: remove, correction: entry.book.correction)
    } label: {
      VStack {
        Thumb(shot: shot, page: page, limit: 480, correction: entry.book.correction).frame(
          height: 136
        ).frame(maxWidth: .infinity)
          .background(
            Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 7)
          )
          .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.secondary.opacity(0.2)))
        if shot.pendingSide != nil && entry.book.correction == nil {
          Text("第 \(shot.number) 拍 · 待分割").font(.caption).foregroundStyle(.orange)
        } else if let page {
          Text("第 \(shot.number) 拍 · \(page.side)").font(.caption)
        } else {
          if let origin = shot.origin {
            Text(origin == .automatic ? "自动拍摄" : origin == .manual ? "手动拍摄" : "相册导入").font(
              .caption2
            ).foregroundStyle(.secondary)
          }
          Text("原图 \(shot.number) · \(entry.pages(shot).count) 页").font(.caption)
        }
      }.fixedSize(horizontal: false, vertical: true).foregroundStyle(.primary)
    }.buttonStyle(.plain).contextMenu {
      Button("删除整张原图", systemImage: "trash", role: .destructive) { deleting = shot }
    }
  }
}

private struct ShotConfirmation: ViewModifier {
  @Binding var shot: Shot?
  let remove: (Shot) -> Void
  func body(content: Content) -> some View {
    content.alert(
      "永久删除这张原图？", isPresented: Binding(get: { shot != nil }, set: { if !$0 { shot = nil } }),
      presenting: shot
    ) { target in
      Button("永久删除", role: .destructive) { remove(target) }
      Button("取消", role: .cancel) {}
    } message: { target in
      Text(
        "第 \(target.number) 拍的原图与\(target.isSpread ? "关联左右页" : "这一页")将一起删除，无法撤销。已有 PDF 和备份仍可能含此内容，可在「更多」中清空。"
      )
    }
  }
}
extension Page {
  var side: String { start > 0 ? "右页" : end < 1 ? "左页" : "单页" }
}

private struct PhotoInspection: View {
  let shot: Shot
  @State private var selected: UUID?
  @State private var scale: CGFloat = 1
  @GestureState private var magnification: CGFloat = 1
  @Environment(\.dismiss) private var dismiss
  @State private var deleting: Shot?
  let remove: (Shot) -> Void
  let correction: SpreadCorrection?
  init(shot: Shot, initial: Page?, remove: @escaping (Shot) -> Void, correction: SpreadCorrection?)
  {
    self.correction = correction
    self.remove = remove
    self.shot = shot
    _selected = State(initialValue: initial?.id)
  }
  var body: some View {
    VStack {
      Picker("原图与分割", selection: $selected) {
        Text("原图").tag(nil as UUID?)
        ForEach(shot.renderedPages(correction)) { p in Text(p.side).tag(Optional(p.id)) }
      }.pickerStyle(.segmented).padding(.horizontal)
      GeometryReader { g in
        let zoom = min(5, max(1, scale * magnification))
        ScrollView([.horizontal, .vertical]) {
          Thumb(
            shot: shot, page: shot.renderedPages(correction).first(where: { $0.id == selected }),
            limit: 4608,
            correction: correction
          )
          .frame(width: g.size.width * zoom, height: g.size.height * zoom)
          .contentShape(Rectangle())
          .onTapGesture(count: 2) { scale = scale > 1 ? 1 : 2.5 }
        }.id(selected)
          .simultaneousGesture(
            MagnifyGesture().updating($magnification) { v, z, _ in z = v.magnification }
              .onEnded { v in scale = min(5, max(1, scale * v.magnification)) })
      }
    }.onChange(of: selected) { _, _ in scale = 1 }
      .toolbar {
        Button("删除整张原图", systemImage: "trash", role: .destructive) { deleting = shot }.tint(.red)
      }
      .modifier(
        ShotConfirmation(
          shot: $deleting,
          remove: { target in
            dismiss()
            remove(target)
          })
      )
      .navigationTitle("第 \(shot.number) 拍").navigationBarTitleDisplayMode(.inline)
  }
}

struct CorrectionEditor: View {
  let entry: LibraryEntry
  @Environment(\.dismiss) private var dismiss
  @State private var correction: SpreadCorrection
  @State private var selected = 0
  @State private var estimating = false
  @State private var issue = ""
  init(entry: LibraryEntry) {
    self.entry = entry
    var initial = SpreadCorrection(rtl: entry.book.rtl)
    if let layout = entry.shots.first(where: { $0.layout?.turn != nil })?.layout,
      let turn = layout.turn, let spine = layout.spine
    {
      initial.rotation = turn == .left ? .left : .right
      initial.seam = spine.middle
    }
    _correction = State(initialValue: entry.book.correction ?? initial)
  }
  var body: some View {
    let spreads = entry.shots.filter { $0.isSpread }
    NavigationStack {
      ScrollView {
        VStack(spacing: 18) {
          if spreads.indices.contains(selected) {
            let shot = spreads[selected]
            Thumb(
              shot: shot, page: nil, limit: 1200,
              correction: SpreadCorrection(rotation: correction.rotation)
            )
            .overlay {
              GeometryReader { proxy in
                Rectangle().fill(.yellow).frame(width: 2).position(
                  x: proxy.size.width * correction.seam, y: proxy.size.height / 2)
              }
            }.frame(maxWidth: .infinity).frame(height: 280)
            if spreads.count > 1 {
              Stepper("预览第 \(shot.number) 拍", value: $selected, in: 0...(spreads.count - 1))
            }
          }
          Picker("旋转", selection: $correction.rotation) {
            ForEach(SpreadCorrection.Rotation.allCases, id: \.self) { r in Text(r.rawValue).tag(r) }
          }.pickerStyle(.segmented)
          Text("把文字转正，再让黄线对准书脊")
          if spreads.indices.contains(selected) {
            Button(estimating ? "正在分析" : "从本拍估算书脊", systemImage: "viewfinder") {
              estimating = true
              let shot = spreads[selected]
              Task {
                defer { estimating = false }
                do {
                  guard
                    let seam = try await Loader.shared.estimate(shot, rotation: correction.rotation)
                  else {
                    issue = "未找到可靠的直线书脊，请拖动滑块调整"
                    return
                  }
                  correction.seam = seam
                  issue = ""
                } catch { issue = error.localizedDescription }
              }
            }
          }
          Slider(value: $correction.seam, in: 0.15...0.85, step: 0.005).accessibilityLabel("书脊位置")
          Picker("阅读顺序", selection: $correction.rtl) {
            Text("先左页").tag(false)
            Text("先右页").tag(true)
          }.pickerStyle(.segmented)
          Text("应用于本书已有和后续的双页拍摄。保留完整画面，单页、原始文件和旧 PDF 不变。").font(.footnote).foregroundStyle(
            .secondary)
          if entry.book.correction != nil { Button("恢复拍摄时的分割") { save(nil) } }
          if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
        }.padding()
      }
      .disabled(estimating)
      .navigationTitle("旋转与分割").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("应用到本书") { save(correction) }.disabled(estimating)
        }
      }
    }
  }
  func save(_ value: SpreadCorrection?) {
    Task {
      do {
        try await Store.shared.setCorrection(value, for: entry.id)
        dismiss()
      } catch { issue = error.localizedDescription }
    }
  }
}
