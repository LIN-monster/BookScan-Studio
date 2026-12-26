import XCTest

final class LibraryTests: XCTestCase {
  @MainActor func testCreateReopen() throws {
    let app = XCUIApplication()
    #if targetEnvironment(simulator)
      app.launchArguments.append("-syntheticSpread")
    #endif
    app.launch()
    let title = "合成测试-" + String(UUID().uuidString.prefix(6))
    let add = app.buttons["新建书籍"]
    XCTAssertTrue(add.waitForExistence(timeout: 15))
    add.tap()
    let field = app.textFields["书名"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText(title)
    app.buttons["创建"].tap()
    let item = app.staticTexts[title]
    XCTAssertTrue(item.waitForExistence(timeout: 8))
    app.terminate()
    app.launch()
    XCTAssertTrue(item.waitForExistence(timeout: 10))
    item.tap()
    XCTAssertTrue(app.buttons["scan"].waitForExistence(timeout: 5))
    #if targetEnvironment(simulator)
      app.buttons["scan"].tap()
      let adjust = app.buttons["手动校准"]
      XCTAssertTrue(adjust.waitForExistence(timeout: 8))
      XCTAssertTrue(app.buttons["手动拍摄"].exists)
      app.buttons["参数"].tap()
      XCTAssertTrue(app.staticTexts["手动拍摄 · 每按一次快门保存一张原图"].waitForExistence(timeout: 5))
      XCTAssertFalse(app.switches["自动拍摄"].exists)
      app.navigationBars.buttons["完成"].tap()
      adjust.tap()
      app.buttons["横书脊 · 左转"].tap()
      XCTAssertTrue(app.buttons["确认范围"].waitForExistence(timeout: 5))
      app.buttons["确认范围"].tap()
      let fixed = app.buttons["调整固定范围"]
      XCTAssertTrue(fixed.waitForExistence(timeout: 5))
      fixed.tap()
      app.buttons["自动识别边界"].tap()
      XCTAssertTrue(adjust.waitForExistence(timeout: 5))
      app.buttons["完成"].tap()
      XCTAssertTrue(app.buttons["scan"].waitForExistence(timeout: 5))
      app.buttons["旋转与分割"].tap()
      app.buttons["左转 90°"].tap()
      app.buttons["应用到本书"].tap()
      app.buttons["原图 · 1"].tap()
      app.buttons["exportPDF"].tap()
      app.buttons["generatePDF"].tap()
      XCTAssertTrue(app.buttons["阅读 PDF"].waitForExistence(timeout: 8))
      // Exercise the actual system sheet without sending the synthetic page anywhere.
      app.buttons["分享"].tap()
      let shareAction = app.descendants(matching: .any).matching(
        NSPredicate(
          format: "label IN %@",
          ["Copy", "拷贝", "复制", "Save to Files", "存储到“文件”", "存储到文件", "コピー", "ファイルに保存"])
      ).firstMatch
      XCTAssertTrue(shareAction.waitForExistence(timeout: 12))
      app.terminate()
      app.launch()
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      item.tap()
      app.buttons["exports"].tap()
      app.buttons["openPDF"].firstMatch.tap()
      app.navigationBars.buttons.element(boundBy: 0).tap()
      app.buttons["删除文件"].firstMatch.tap()
      app.alerts.buttons["永久删除"].tap()
      XCTAssertTrue(app.staticTexts["暂无已完成的导出文件"].waitForExistence(timeout: 5))
      app.buttons["完成"].tap()
      app.staticTexts["第 1 拍 · 左页"].tap()
      app.buttons["删除整张原图"].tap()
      app.alerts.buttons["永久删除"].tap()
      XCTAssertTrue(app.staticTexts["还没有书页"].waitForExistence(timeout: 5))
      app.navigationBars.buttons.element(boundBy: 0).tap()
      XCTAssertTrue(item.waitForExistence(timeout: 5))
      item.swipeLeft()
      app.buttons["删除"].firstMatch.tap()
      app.alerts.buttons["取消"].tap()
      XCTAssertTrue(item.exists)
      if !app.buttons["删除"].firstMatch.exists { item.swipeLeft() }
      app.buttons["删除"].firstMatch.tap()
      app.alerts.buttons["永久删除"].tap()
      XCTAssertTrue(item.waitForNonExistence(timeout: 5))
      app.terminate()
      app.launch()
      XCTAssertTrue(add.waitForExistence(timeout: 10))
      XCTAssertFalse(item.exists)
    #endif
  }
}

#if targetEnvironment(simulator)
  extension LibraryTests {
    @MainActor func testExportChoicesAndRecovery() throws {
      let app = XCUIApplication()
      app.launchArguments = ["-numberedSpreads", "-unfinishedRequest"]
      app.launch()
      let title = "BookScan-" + String(UUID().uuidString.prefix(6)) + "-12345678901234567890"
      let add = app.buttons["新建书籍"]
      XCTAssertTrue(add.waitForExistence(timeout: 20))
      add.tap()
      let field = app.textFields["书名"]
      field.tap()
      field.typeText(title)
      app.buttons["创建"].tap()
      let item = app.staticTexts[title]
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      item.tap()
      let open = app.buttons["exportPDF"]
      XCTAssertTrue(open.waitForExistence(timeout: 5))
      XCTAssertFalse(open.isEnabled)
      app.buttons["核对未保存的拍摄"].tap()
      app.alerts.buttons["已核对并排除"].tap()
      XCTAssertTrue(open.wait(for: \.isEnabled, toEqual: true, timeout: 8))
      open.tap()
      let generate = app.buttons["generatePDF"]
      XCTAssertTrue(generate.waitForExistence(timeout: 6))
      XCTAssertEqual(generate.label, "生成普通 PDF · 2 页")
      app.buttons["ocrPDF"].tap()
      XCTAssertEqual(generate.label, "生成可搜索 PDF · 2 页")
      app.buttons["split"].tap()
      XCTAssertEqual(generate.label, "生成可搜索 PDF · 4 页")
      app.buttons["plainPDF"].tap()
      XCTAssertEqual(generate.label, "生成普通 PDF · 4 页")
      app.buttons["ocrPDF"].tap()
      if !generate.isHittable { app.swipeUp() }
      generate.tap()
      let reader = app.buttons["阅读 PDF"]
      XCTAssertTrue(reader.waitForExistence(timeout: 60))
      app.buttons["完成"].tap()
      open.tap()
      XCTAssertEqual(generate.label, "生成普通 PDF · 2 页")
      app.buttons["取消"].tap()
      XCTAssertTrue(open.waitForExistence(timeout: 5))
    }
  }
#endif

#if targetEnvironment(simulator)
  extension LibraryTests {
    @MainActor func testEmptyOCRNeverSharesEarlierPDF() throws {
      let app = XCUIApplication()
      app.launchArguments = ["-syntheticSpread"]
      app.launch()
      let title = "Blank-" + String(UUID().uuidString.prefix(6))
      let add = app.buttons["新建书籍"]
      XCTAssertTrue(add.waitForExistence(timeout: 20))
      add.tap()
      let field = app.textFields["书名"]
      field.tap()
      field.typeText(title)
      app.buttons["创建"].tap()
      let item = app.staticTexts[title]
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      item.tap()
      let open = app.buttons["exportPDF"]
      let generate = app.buttons["generatePDF"]
      open.tap()
      generate.tap()
      XCTAssertTrue(app.buttons["分享"].waitForExistence(timeout: 10))
      app.buttons["完成"].tap()
      open.tap()
      app.buttons["ocrPDF"].tap()
      generate.tap()
      XCTAssertTrue(app.buttons["改用普通 PDF"].waitForExistence(timeout: 30))
      XCTAssertFalse(app.buttons["分享"].exists)
      XCTAssertFalse(app.buttons["阅读 PDF"].exists)
      app.buttons["改用普通 PDF"].tap()
      generate.tap()
      XCTAssertTrue(app.buttons["阅读 PDF"].waitForExistence(timeout: 10))
      app.buttons["完成"].tap()
      app.buttons["exports"].tap()
      XCTAssertTrue(app.buttons["openPDF"].firstMatch.waitForExistence(timeout: 5))
      XCTAssertEqual(app.buttons.matching(identifier: "openPDF").count, 1)
    }
  }
#endif
