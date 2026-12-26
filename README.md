# BookScan Studio

面向 iPhone 的本地书籍扫描工具。按书管理原片，逐张拍摄，调整双页拆分和阅读顺序，导出图像 PDF 或带可搜索文字层的 PDF。文字识别结果需要人工核对，原片是校对依据。

这是独立的私有候选源码，使用 Codex 辅助开发和测试。未选择项目开源许可证，未授予公众复制、修改、分发或商业使用的许可。第三方组件各自的条款见 [依赖与权利说明](THIRD_PARTY_NOTICES.md)。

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

## 使用

新建书籍并选择阅读方向，允许相机访问后拍摄。等待保存确认，检查边缘、书脊和页序，再选择导出模式。需要搜索时抽查人名、数字和生僻字。仅处理有权使用的材料。

- [架构与隐私](Docs/Architecture.md)
- [测试与性能工具](Docs/Testing.md)
