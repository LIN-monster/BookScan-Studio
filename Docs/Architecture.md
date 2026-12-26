# 架构与隐私

## 数据流

1. BookScan/App 下的 SwiftUI 界面负责书库、拍摄、页面检查与导出。SimulatorFixture 只在模拟器编译，使用程序生成的测试图形。
2. Camera 通过 AVFoundation 获取影像。Core/ManualShutter 与 App/Scanner 协调拍摄及保存状态。只有原片提交成功后才能计入已保存数量。
3. Core/Store 管理本地文件和 SQLite 索引。逻辑拆页与原片分离。BookLayout、SpreadAxis、PageCrop 和 ReadingDirection 处理几何与顺序，Processor 处理图像。
4. Export 与 ExportWork 管理导出。Vision 在设备上识别文字，Core Text 和 Quartz 生成文字层与图像。PDFBatches 对应用自己的 Quartz 输出分段处理，每段最多 16 页。OCRUnicodeMap 处理可明确消歧的字形映射。不要将外部 PDF 直接交给这些内部工具。

## 隐私边界

相机权限用于拍摄。原片、书名、索引、导出工作文件和成品在本地处理。应用不要求云端 OCR 或分析服务。系统备份及用户选择的分享目标可能把文件带出设备。可搜索 PDF 包含可复制的文字，删除应用内副本不会撤回已分享文件。

PrivacyInfo.xcprivacy 声明无跟踪、无采集，列出磁盘空间 E174.1 与文件时间戳 C617.1。每次改变数据使用方式或准备上架时应结合实际行为重新核验。测试输出、诊断日志与签名配置不得提交。
