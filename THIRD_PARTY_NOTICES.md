# 依赖与权利说明

本快照不包含第三方安装包、Apple SDK、字库、成品 PDF、音频或教材图片。Package.swift 只定义本地目标。以下信息不构成对项目代码的许可。

| 组件 | 调用位置与用途 | 许可边界 |
| --- | --- | --- |
| [SQLite](https://www.sqlite.org/copyright.html) | Core/Store.swift，系统数据库 | SQLite 核心按上游声明属于公有领域，可商用，一般无署名要求。系统二进制未分发。 |
| [zlib](https://www.zlib.net/zlib_license.html) | Core/OCRUnicodeMap.swift，压缩流 | zlib 许可允许商业使用。分发源码须保留声明，标明修改且不得冒认来源。仅调用系统库。 |
| [pypdf](https://github.com/py-pdf/pypdf/blob/main/LICENSE) | Tools/check_matrix.py，本地校验，验证版本 6.21.4 | BSD-3-Clause，可商用。再分发须按条款保留版权、条件与免责说明，不得暗示背书。 |
| [Pillow](https://github.com/python-pillow/Pillow/blob/main/LICENSE) | 同一工具的 --markers 模式，验证版本 13.0.0 | MIT-CMU 系许可，可商用。再分发时遵守上游版权、许可声明与名称使用条件，并核对所带编解码库。 |

两个 Python 包由使用者单独提供，不链接到应用。若引入上述组件源码、wheel 或二进制，应补齐相应版本所需的完整声明。

## Apple 平台

SwiftUI、AVFoundation、Vision、PDFKit、Core Graphics、Core Text 等由系统提供，受适用的 [Xcode 与 SDK 条款](https://www.apple.com/legal/sla/docs/xcode.pdf) 和 [开发者协议](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/) 约束。应用按名称调用 SF Symbols，仅用于 Apple 平台界面，不授予提取图标、用作商标或跨平台分发的权利。

Export.swift 按名称请求 Helvetica，测试还使用 PingFangSC-Regular 与 HiraginoSans-W4。Quartz 可能在 PDF 中嵌入字体或回退字体子集。公开样张和商业分发前需按实际字体版本及用途核实嵌入许可。不得从系统提取字体随库发布。

Camera.swift 调用公开函数 AudioServicesPlaySystemSound，编号 1057 的公开支持范围和长期可用性未确认。没有分发声音文件。发布前需核实该编号或另行批准替代方案。

## 尚未确认的来源

PDFBatches.swift 仅针对本应用新建的经典交叉引用表，OCRUnicodeMap.swift 利用系统 Unicode 规范化处理部分汉字映射。内部开发记录能够定位这些实现进入工程的时间，尚无独立证明排除外部片段或确认完整权属。本次复核未发现上述实现或几何处理代码存在具体的第三方许可冲突。Codex 辅助开发不能证明原创或许可。项目的 [MIT 许可证](LICENSE) 仅适用于授权人有权许可的内容。
