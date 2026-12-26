# 测试与性能工具

从仓库根目录运行，使用全新的临时目录。核心测试不需要 Python 依赖。

```sh
work=$(mktemp -d)
mkdir "$work/matrix"
BOOKSCAN_MATRIX="$work/matrix" swift test --scratch-path "$work/build"
swiftc -O BookScan/Core/*.swift Tools/BatchStorage.swift -o "$work/batch"
"$work/batch" 3 --spreads
```

Swift 测试覆盖存储、保存失败、拆页与顺序、导出边界和文字提取。BatchStorage 在临时书库生成合成图，检查重复导出、分享副本、取消和删除后的状态。参数为正整数原片数。性能数据仅适用于运行它的主机。

在具备 pypdf 和 Pillow 的独立 Python 环境中，可从上一步的合成文件交叉检查九组页数、图像流、页序标记和汉字映射。请勿使用禁用断言的 Python 模式。

```sh
python3 Tools/check_matrix.py "$work/matrix" --markers --han
```

仅编译模拟器 UI 测试目标

```sh
xcodebuild -project BookScan.xcodeproj -scheme BookScan \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$work/ui" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build-for-testing
```

执行 UI 测试时使用全新的隔离模拟器，在 Xcode 中选择 Product → Test。测试可创建书籍并通过系统文件界面保存副本。系统语言、授权弹窗和文件提供器会影响结果。编译成功不能证明 UI 测试通过。实物拍摄、发热、耗电及长书可靠性须在获准的专用设备上另测。
