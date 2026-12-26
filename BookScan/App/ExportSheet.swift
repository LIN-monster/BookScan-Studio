import SwiftUI

struct ExportSheet: View {
  let entry: LibraryEntry
  let options: Processing
  let leaveBook: () -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var searchable = false
  @State private var whole = true
  @State private var job: Task<Void, Never>?
  @State private var stage = ""
  @State private var cancelling = false
  @State private var cancelled = false
  @State private var result: LocalExport?
  @State private var issue = ""
  @State private var failure: OCRFailure?
  @State private var generation = UUID()

  var body: some View {
    NavigationStack {
      Form {
        if let file = result {
          Section("已验证并保存") {
            Text(file.summary ?? "PDF")
            Text(file.url.lastPathComponent).font(.caption).textSelection(.enabled)
              .accessibilityLabel("PDF 文件名").accessibilityValue(file.url.lastPathComponent)
            Text(ByteCountFormatter.string(fromByteCount: Int64(file.bytes), countStyle: .file))
            NavigationLink("阅读 PDF") { Reader(file: file.url) }
          }
          Section {
            ShareLink(item: file.url) {
              Label("分享", systemImage: "square.and.arrow.up").frame(
                maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent).tint(.scanAction)
            Button("返回书架") {
              dismiss()
              leaveBook()
            }
          }
        } else if job != nil {
          Section {
            ProgressView(cancelling ? "正在取消" : stage).accessibilityIdentifier("exportProgress")
            Text("取消后保留已保存的照片，重新导出将从第一页开始。").font(.footnote)
            Button("取消导出", role: .cancel) { cancel() }.disabled(cancelling).accessibilityIdentifier(
              "cancelExport")
          }
        } else {
          if !issue.isEmpty {
            Section {
              Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
              if let failure {
                Button("重试识别") { generate() }
                if failure.canKeep {
                  Button("重新生成并保留部分结果（部分页面不可搜索）") { generate(accepted: failure.pages) }
                }
                Button("改用普通 PDF") {
                  searchable = false
                  clearError()
                }
              }
            }
          }
          Section("文件类型") {
            choice("普通 PDF", "保留扫描图片，导出更快", !searchable, "plainPDF") { searchable = false }
            choice("可搜索 PDF（OCR）", "在本机识别文字，保留原始图像", searchable, "ocrPDF") { searchable = true }
            if searchable { Text("手写公式可能无法准确识别，仍可查看原图。").font(.footnote) }
          }
          if entry.count > entry.shots.count {
            Section("页面排版") {
              choice("保留跨页", "每张照片生成一页", whole, "whole") { whole = true }
              choice(
                "拆成单页",
                (entry.book.correction?.rtl ?? entry.book.rtl)
                  ? "从右到左，待分割照片保留整张" : "从左到右，待分割照片保留整张", !whole, "split"
              ) { whole = false }
            }
          }
        }
      }.safeAreaInset(edge: .bottom) {
        if job == nil && result == nil {
          let count = entry.outputPages(originals: whole).count
          VStack(spacing: 6) {
            if cancelled {
              Label("已取消，已保存的照片会保留", systemImage: "info.circle").font(.footnote)
            }
            Text("\(entry.shots.count) 张照片 · \(count) 页").accessibilityIdentifier("outputCount")
            Button {
              generate()
            } label: {
              Text("生成\(searchable ? "可搜索" : "普通") PDF · \(count) 页").frame(
                maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.borderedProminent).tint(.scanAction).accessibilityIdentifier(
              "generatePDF")
          }.padding(.horizontal).padding(.vertical, 8).background(.bar)
        }
      }.navigationTitle(result == nil ? "导出 PDF" : "导出结果")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          if job == nil {
            ToolbarItem(placement: .cancellationAction) {
              Button(result == nil ? "取消" : "完成") { dismiss() }
            }
          }
        }
    }.interactiveDismissDisabled(job != nil)
      .onReceive(
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
      ) { _ in cancel() }
      .onReceive(
        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
      ) { _ in cancel() }
  }

  private func choice(
    _ title: String, _ detail: String, _ selected: Bool, _ id: String,
    _ action: @escaping () -> Void
  ) -> some View {
    Button {
      action()
      clearError()
    } label: {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text(title).foregroundStyle(.primary)
          ViewThatFits(in: .horizontal) {
            Text(detail).fixedSize()
            Text(detail).fixedSize(horizontal: false, vertical: true)
          }.font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(.tint)
      }.frame(minHeight: 44).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityIdentifier(id).accessibilityAddTraits(
      selected ? .isSelected : [])
  }
  private func clearError() {
    issue = ""
    cancelled = false
    failure = nil
  }
  private func cancel() {
    guard let job else { return }
    cancelling = true
    job.cancel()
  }
  private func generate(accepted: [Int] = []) {
    guard job == nil else { return }
    clearError()
    cancelling = false
    stage = "正在准备"
    let token = UUID()
    generation = token
    job = Task {
      defer { job = nil }
      do {
        let url = try await Exporter.shared.pdf(
          entry, store: .shared, searchable: searchable, dpi: options.dpi,
          processing: options, originals: whole, acceptingFailures: accepted
        ) { message in
          Task { @MainActor in if generation == token { stage = message } }
        }
        guard
          let file = try await Store.shared.exports(for: entry.id).first(where: {
            $0.url.lastPathComponent == url.lastPathComponent
          })
        else {
          throw ScanError("找不到刚生成的文件，请重新检查")
        }
        result = file
      } catch is CancellationError { cancelled = true } catch {
        failure = error as? OCRFailure
        issue = error.localizedDescription
      }
    }
  }
}
