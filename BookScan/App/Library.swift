import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

extension Color {
  static let scanAction = Color(red: 0, green: 0.38, blue: 0.37)
}

@main struct BookScanApp: App {
  var body: some Scene { WindowGroup { Library() } }
}

struct Library: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var books = [LibraryEntry]()
  @State private var title = ""
  @State private var rtl = false
  @State private var adding = false
  @State private var query = ""
  @State private var picking = false
  @State private var restoring = false
  @State private var deleting: LibraryEntry?
  @State private var problem = ""
  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        shelf
        if query.isEmpty, let recent = books.first {
          let action = recent.shots.isEmpty ? "开始拍摄" : "继续拍摄"
          NavigationLink {
            Detail(entry: recent, startScanning: true)
          } label: {
            HStack(spacing: 12) {
              Image(systemName: "camera.fill").font(.title3)
              Group {
                if typeSize >= .xxLarge {
                  VStack(alignment: .leading, spacing: 2) {
                    Text(action).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text("《\(recent.book.title)》").font(.subheadline).lineLimit(2)
                      .truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
                  }
                } else {
                  ViewThatFits(in: .horizontal) {
                    Text("\(action) · \(recent.book.title)").font(.headline).fixedSize()
                    Text("\(action) · \(recent.book.title)").font(.subheadline.weight(.semibold))
                      .lineLimit(3).truncationMode(.middle).fixedSize(
                        horizontal: false, vertical: true)
                  }
                }
              }.frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
              Image(systemName: "chevron.right").font(.caption.bold())
            }.padding(.horizontal, 20).padding(.vertical, 8).frame(minHeight: 56)
              .foregroundStyle(scheme == .dark ? Color.black : Color.white)
              .background(.tint, in: RoundedRectangle(cornerRadius: 24))
              .contentShape(Rectangle())
          }.buttonStyle(.plain)
            .accessibilityLabel("\(action) · \(recent.book.title)")
            .padding(.horizontal).padding(.vertical, 6).background(.bar)
        }
      }.navigationTitle("书库")
        .alert(
          "永久删除整本书？",
          isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
          presenting: deleting
        ) { item in
          Button("永久删除", role: .destructive) {
            restoring = true
            Task {
              defer { restoring = false }
              do {
                try await Store.shared.permanentlyDelete(.book, from: item)
                await refresh()
              } catch {
                await refresh()
                problem = error.localizedDescription
              }
            }
          }
          Button("取消", role: .cancel) {}
        } message: { item in
          Text(
            "《\(item.book.title)》的 \(item.shots.count) 张原图（\(item.count) 页）、应用内 PDF、备份和其他项目文件都将永久删除，无法撤销。已另存的副本不受影响。"
          )
        }.searchable(text: $query, prompt: "搜索书名")
        .toolbar {
          Button("恢复备份", systemImage: "archivebox") { picking = true }
          Button {
            adding = true
          } label: {
            HStack(spacing: 4) {
              Image(systemName: "plus")
              Text("新建")
            }
          }.accessibilityLabel("新建书籍").accessibilityIdentifier("新建书籍")
        }
        .disabled(restoring)
        .overlay { if restoring { ProgressView("正在处理") } }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
          restoring = true
          Task {
            defer { restoring = false }
            do {
              try await Store.shared.restore(result.get())
              await refresh()
            } catch { problem = error.localizedDescription }
          }
        }
        .sheet(isPresented: $adding) {
          NavigationStack {
            Form {
              TextField("书名", text: $title)
              Toggle("从右到左阅读", isOn: $rtl)
            }.navigationTitle("新建书籍")
              .toolbar {
                Button("创建") {
                  let book = Book(title: title, rtl: rtl)
                  adding = false
                  Task {
                    do {
                      try await Store.shared.create(book)
                      #if targetEnvironment(simulator)
                        try await SimulatorFixture.populate(book)
                      #endif
                      title = ""
                      await refresh()
                    } catch { problem = error.localizedDescription }
                  }
                }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              }
          }.presentationDetents([.medium])
        }.task { await refresh() }
    }.tint(scheme == .dark ? .mint : Color.scanAction)
  }
  private var shelf: some View {
    List {
      if !problem.isEmpty { Text(problem).foregroundStyle(.red) }
      if books.isEmpty {
        ContentUnavailableView(
          "新建第一本书", systemImage: "books.vertical", description: Text("轻点右上角的加号，开始离线扫描。"))
      }
      ForEach(
        books.filter { query.isEmpty || $0.book.title.localizedCaseInsensitiveContains(query) }
      ) { item in
        NavigationLink {
          Detail(entry: item)
        } label: {
          HStack(spacing: 14) {
            Group {
              if let shot = item.shots.first {
                Thumb(shot: shot, page: nil, limit: 260, correction: item.book.correction)
                  .padding(3)
              } else {
                Image(systemName: "book.closed").font(.title2).foregroundStyle(.secondary)
              }
            }.frame(width: 64, height: 84)
              .background(
                Color(uiColor: .secondarySystemBackground),
                in: RoundedRectangle(cornerRadius: 7)
              )
              .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
              Text(item.book.title).font(.headline).fixedSize(horizontal: false, vertical: true)
              Text(
                "\(item.shots.count) 张照片 · \((item.book.correction?.rtl ?? item.book.rtl) ? "从右到左" : "从左到右")"
              )
              .font(.subheadline)
              if !item.warnings.isEmpty {
                Label("有待恢复记录", systemImage: "exclamationmark.triangle").foregroundStyle(
                  .orange
                )
                .font(.footnote)
              } else if let summary = item.latestPDF {
                Label(summary, systemImage: "doc.text").font(.footnote).foregroundStyle(
                  .secondary)
              }
              Text(item.modified.formatted(date: .numeric, time: .shortened)).font(.caption)
                .foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
          }.padding(.vertical, 5)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
          Button("删除", role: .destructive) { deleting = item }
        }
      }
    }
  }
  func refresh() async {
    do {
      books = try await Store.shared.load()
      problem = await Store.shared.issues.joined(separator: "\n")
    } catch { problem = error.localizedDescription }
  }
}

struct Detail: View {
  @State var entry: LibraryEntry
  var startScanning = false
  @State private var openedScanner = false
  @State private var originals = false
  @State private var correcting = false
  @State private var fileCount = 0
  @State private var managing = false
  @State private var clearing = false
  @State private var reviewing = false
  @State private var scanning = false
  @State private var selection: PhotosPickerItem?
  @State private var working = false
  @State private var issue = ""
  @Environment(\.dismiss) private var dismiss
  @State private var exporting = false
  @State private var archive: URL?
  @State private var processing = Processing(profile: .original)
  @State private var task: Task<Void, Never>?
  var body: some View {
    VStack {
      if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
      if !entry.warnings.isEmpty {
        ScrollView { Text(entry.warnings.joined(separator: "\n")).foregroundStyle(.orange) }.frame(
          maxHeight: 90)
        if !entry.unfinished.isEmpty {
          Button("核对未保存的拍摄") { reviewing = true }
            .alert("确认排除未保存的请求？", isPresented: $reviewing) {
              Button("已核对并排除") {
                Task {
                  do {
                    try await Store.shared.acknowledge(entry)
                    await reload()
                  } catch { issue = error.localizedDescription }
                }
              }
              Button("取消", role: .cancel) {}
            } message: {
              Text("请先检查照片并补拍。只排除上方未确认的请求，不删除原图，缺失的已保存记录仍会阻止导出。")
            }
        }
        Button("重新检查") { Task { await reload() } }.accessibilityIdentifier("recheck")
      }
      if working {
        HStack {
          ProgressView()
          if let task { Button("取消导出") { task.cancel() } }
        }
      }
      if let archive { ShareLink(item: archive) { Label("保存项目备份到文件", systemImage: "archivebox") } }
      HStack {
        Button {
          managing = true
        } label: {
          Label("导出文件 · \(fileCount)", systemImage: "folder")
            .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44).contentShape(
              Rectangle())
        }.accessibilityIdentifier("exports")
        Spacer()
        Button {
          correcting = true
        } label: {
          Label("旋转与分割", systemImage: "rotate.left")
            .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44).contentShape(
              Rectangle())
        }
      }.font(.subheadline).padding(.horizontal).disabled(working)
      Gallery(entry: entry, remove: { remove(.shot($0)) }, originals: $originals).disabled(working)
        .sheet(isPresented: $exporting, onDismiss: { Task { await refreshCount() } }) {
          ExportSheet(entry: entry, options: processing) { dismiss() }
        }
      if entry.shots.isEmpty { Text("请先拍摄或导入照片，再导出 PDF").font(.footnote) }
      HStack {
        PhotosPicker(selection: $selection, matching: .images) {
          Label("导入单页", systemImage: "photo").labelStyle(.iconOnly).frame(width: 44, height: 44)
        }
        Spacer()
        Button {
          scanning = true
        } label: {
          Label("继续拍摄", systemImage: "viewfinder").fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44)
        }.buttonStyle(.bordered).accessibilityIdentifier("scan")
        Button {
          exporting = true
        } label: {
          Text("导出 PDF").fontWeight(.semibold).fixedSize(horizontal: false, vertical: true).frame(
            maxWidth: .infinity, minHeight: 44)
        }.buttonStyle(.borderedProminent).tint(.scanAction)
          .disabled(entry.shots.isEmpty || !entry.warnings.isEmpty).accessibilityIdentifier(
            "exportPDF")
      }.font(.subheadline).padding(.horizontal).padding(.vertical, 6).background(.bar).disabled(
        working)
    }.navigationTitle(entry.book.title).navigationBarTitleDisplayMode(.inline)
      .navigationBarBackButtonHidden(working)
      .toolbar {
        Menu("更多", systemImage: "ellipsis.circle") {
          Button("清空本书导出文件", systemImage: "trash", role: .destructive) { clearing = true }
          Button("备份原图和页序") {
            archive = nil
            working = true
            issue = ""
            task = Task {
              defer {
                working = false
                task = nil
              }
              do {
                archive = try await Store.shared.backup(entry)
                await refreshCount()
              } catch {
                issue = error.localizedDescription
              }
            }
          }
          Picker("画质", selection: $processing.profile) {
            ForEach(Profile.allCases, id: \.self) { profile in Text(profile.rawValue).tag(profile) }
          }
          Picker("名义 DPI", selection: $processing.dpi) {
            ForEach([150.0, 200, 300], id: \.self) { dpi in Text("\(Int(dpi))").tag(dpi) }
          }
        }.disabled(working)
      }
      .task {
        if startScanning && !openedScanner {
          openedScanner = true
          scanning = true
        }
        await refreshCount()
      }
      .onReceive(
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
      ) { _ in task?.cancel() }
      .onReceive(
        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
      ) { _ in
        task?.cancel()
        Processor.context.clearCaches()
      }
      .sheet(isPresented: $correcting, onDismiss: { Task { await reload() } }) {
        CorrectionEditor(entry: entry)
      }
      .sheet(isPresented: $managing, onDismiss: { Task { await reload() } }) {
        ExportFiles(book: entry.book)
      }
      .alert("永久清空本书导出文件？", isPresented: $clearing) {
        Button("永久删除", role: .destructive) { remove(.exports) }
        Button("取消", role: .cancel) {}
      } message: {
        Text("将删除本书在应用内的全部 PDF、项目备份、导出记录和未完成的导出文件。保留原图和书页。无法撤销，已另存的副本不受影响。")
      }
      .fullScreenCover(
        isPresented: $scanning,
        onDismiss: {
          // Keep the previous page count out of the export sheet until the new shot is loaded.
          working = true
          Task {
            defer { working = false }
            await reload()
          }
        }
      ) {
        Scanner(entry: entry)
      }
      .onChange(of: selection) { _, item in
        guard let item else { return }
        working = true
        Task {
          defer {
            selection = nil
            working = false
          }
          do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
              throw ScanError("未读到照片")
            }
            _ = try await Store.shared.save(data, book: entry.book, split: nil, origin: .imported)
            await reload()
          } catch { issue = error.localizedDescription }
        }
      }
  }
  func refreshCount() async {
    do { fileCount = try await Store.shared.exports(for: entry.id).count } catch {
      issue = error.localizedDescription
    }
  }
  func remove(_ target: Removal) {
    working = true
    archive = nil
    Task {
      defer { working = false }
      do {
        try await Store.shared.permanentlyDelete(target, from: entry)
        await reload()
      } catch {
        await reload()
        issue = error.localizedDescription
      }
    }
  }
  func reload() async {
    do {
      if let fresh = try await Store.shared.load(only: entry.id).first {
        entry = fresh
      } else {
        throw ScanError("未能重新读取书籍，请返回书库检查")
      }
      archive = nil
      issue = ""
      await refreshCount()
    } catch { issue = error.localizedDescription }
  }
}
struct Reader: UIViewRepresentable {
  let file: URL
  func makeUIView(context: Context) -> PDFView {
    let view = PDFView()
    view.autoScales = true
    return view
  }
  func updateUIView(_ view: PDFView, context: Context) {
    if view.document?.documentURL != file { view.document = PDFDocument(url: file) }
  }
}

private struct ExportFiles: View {
  let book: Book
  @Environment(\.dismiss) private var dismiss
  @State private var files = [LocalExport]()
  @State private var pending: LocalExport?
  @State private var issue = ""
  @State private var busy = false
  var body: some View {
    NavigationStack {
      List {
        if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
        if files.isEmpty { Text("暂无已完成的导出文件") }
        ForEach(files) { file in
          HStack {
            VStack(alignment: .leading, spacing: 6) {
              if file.isPDF {
                NavigationLink(file.summary ?? "查看 PDF") {
                  Reader(file: file.url).navigationTitle("PDF").toolbar {
                    ShareLink(item: file.url)
                  }
                }.accessibilityIdentifier("openPDF")
              } else {
                Text("项目备份")
              }
              Text(detail(file)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            ShareLink(item: file.url) { Label("分享文件", systemImage: "square.and.arrow.up") }
              .buttonStyle(.borderless).labelStyle(.iconOnly)
            Button("删除文件", systemImage: "trash", role: .destructive) { pending = file }
              .buttonStyle(.borderless).labelStyle(.iconOnly)
          }
        }
      }.disabled(busy)
        .navigationTitle("导出文件").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("完成") { dismiss() } }
        .alert(
          "永久删除文件？",
          isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
          presenting: pending
        ) { file in
          Button("永久删除", role: .destructive) {
            busy = true
            Task {
              defer { busy = false }
              do {
                try await Store.shared.deleteExport(file, book: book.id)
                issue = ""
              } catch { issue = error.localizedDescription }
              await refresh()
            }
          }
          Button("取消", role: .cancel) {}
        } message: { file in
          Text(
            "《\(book.title)》\(file.isPDF ? "PDF 及其导出记录" : "项目备份")\n\(detail(file))\n无法撤销。书中原图和已另存的副本不受影响。"
          )
        }
        .task { await refresh() }
    }
  }
  func detail(_ file: LocalExport) -> String {
    file.date.formatted(date: .numeric, time: .standard) + " · "
      + ByteCountFormatter.string(fromByteCount: Int64(file.bytes), countStyle: .file)
  }
  func refresh() async {
    do { files = try await Store.shared.exports(for: book.id) } catch {
      issue = error.localizedDescription
    }
  }
}
