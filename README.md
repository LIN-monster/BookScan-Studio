# BookScan Studio

面向 iPhone 的本地书籍扫描工具。按书管理原片，逐张拍摄，调整双页拆分和阅读顺序，导出图像 PDF 或带可搜索文字层的 PDF。文字识别结果需要人工核对，原片是校对依据。

本项目使用 Codex 辅助开发和测试。

BookScan Studio is an iPhone app that processes book scans on your device. Capture pages one photo at a time, keep the original photos organized by book, and adjust where to split two-page spreads and how to order the pages. Export an image-only PDF or a PDF with a searchable text layer. Check the recognized text against the original photos for accuracy.

Codex assisted with development and testing.

## 设计初衷

BookScan Studio 的设计初衷，是解决传统扫描与 PDF 制作工具在处理大量书页时效率不足的问题，让整本书的数字化变得更加简单、高效。

无论是大学期末备考、教材整理，还是大规模学习资料的数字化，都可以通过连续拍摄、双页拆分和 PDF 导出，减少繁琐的操作与文件整理成本。

尤其是在 AI 时代，信息的获取、整理与理解变得愈发重要。BookScan Studio 希望搭建一座连接纸质知识与数字化学习的桥梁，让书本中的知识更容易被保存、检索、阅读和利用。

## Why BookScan Studio?

BookScan Studio was built to solve a simple problem: traditional scanning tools are great for a few pages, but scanning an entire book can be tedious and time-consuming.

Whether you're preparing for finals, organizing course materials, or digitizing an entire textbook, BookScan Studio makes it easier to capture pages, split two-page spreads, and turn them into a single PDF without having to manage hundreds of individual files.

In the age of AI, the ability to access, organize, and understand information matters more than ever. BookScan Studio aims to bridge the gap between physical books and digital learning, making knowledge easier to preserve, search, and use in AI-assisted study workflows.

## 许可证

LIN-monster 有权授权的项目代码和文档采用 [MIT 许可证](LICENSE)。你可以使用、修改、分发和商用这些内容。复制或分发软件的全部或实质部分时，请保留版权声明及许可声明。

本项目的 MIT 许可不涵盖 Apple SDK、系统框架、字体、SF Symbols、系统声音及其他第三方材料。相关使用条件与来源说明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## License

The project code and documentation that LIN-monster has the right to license are available under the [MIT License](LICENSE). You may use, modify, and distribute these materials, including for commercial purposes. Include the copyright and permission notices in all copies or substantial portions of the software.

The MIT License for this project does not cover Apple SDKs, system frameworks, fonts, SF Symbols, system sounds, or other third-party materials. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for applicable terms and source information.

## 安装与构建

使用带 iOS SDK 的正式版 Xcode。应用最低 iOS 17，核心测试需要 macOS 14 或以上及 Swift 5.9 或以上。验证环境使用 Xcode 27.3。打开 BookScan.xcodeproj，选择共享方案 BookScan。Swift Package 只包含核心和单元测试。

无需签名的编译示例

```sh
work=$(mktemp -d)
xcodebuild -project BookScan.xcodeproj -scheme BookScan -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$work/ios" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

在自己的设备上开发时，为应用与 UI 测试目标分别设置唯一 Bundle ID，在 Signing & Capabilities 选择自己的 Team。占位标识用于隔离开发数据。不要用此工程覆盖现有安装或提交本地签名信息。

## Setup and Build

Use a stable release of Xcode with the iOS SDK. The app requires iOS 17 or later. Running the core tests requires macOS 14 or later and Swift 5.9 or later. The project was verified with Xcode 27.3. Open `BookScan.xcodeproj` and select the shared `BookScan` scheme. The Swift package includes only the core library and its unit tests.

To build without code signing, run the following command from the project root.

```sh
work=$(mktemp -d)
xcodebuild -project BookScan.xcodeproj -scheme BookScan -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$work/ios" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

To run the app on your own device, assign a unique bundle ID to each target (the app and its UI tests). Select your team under **Signing & Capabilities** for each target. The placeholder IDs keep development data separate. Avoid overwriting an existing installation, and keep local signing details out of version control.

## 使用

新建书籍并选择阅读方向，允许相机访问后拍摄。等待保存确认，检查边缘、书脊和页序，再选择导出模式。需要搜索时抽查人名、数字和生僻字。仅处理有权使用的材料。

- [架构与隐私](Docs/Architecture.md)
- [测试与性能工具](Docs/Testing.md)

## How to Use BookScan Studio

Create a book and choose the reading direction. Allow camera access, then start taking photos. Wait for the app to confirm each save. Before choosing an export mode, check the page edges, the spine, and the page order. If you plan to search the PDF, spot-check names, numbers, and uncommon characters. Scan only materials you have the right to use.

- [Architecture and Privacy](Docs/Architecture.md)
- [Testing and Performance Tools](Docs/Testing.md)
