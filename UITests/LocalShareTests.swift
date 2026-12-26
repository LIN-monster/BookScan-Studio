#if targetEnvironment(simulator) && LOCAL_SHARE_TEST
  import XCTest

  // Run only on a newly created disposable simulator with no cloud account.
  final class LocalShareTests: XCTestCase {
    @MainActor func testSaveLocalCopy() throws {
      let app = XCUIApplication()
      app.launchArguments.append("-syntheticSpread")
      app.launch()
      let title = "本地测试-" + String(UUID().uuidString.prefix(6))
      let add = app.buttons["新建书籍"]
      XCTAssertTrue(add.waitForExistence(timeout: 20))
      add.tap()
      let field = app.textFields["书名"]
      XCTAssertTrue(field.waitForExistence(timeout: 6))
      field.tap()
      field.typeText(title)
      app.buttons["创建"].tap()
      let item = app.staticTexts[title]
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      item.tap()
      app.buttons["exportPDF"].tap()
      app.buttons["generatePDF"].tap()
      let share = app.buttons["分享"]
      XCTAssertTrue(share.waitForExistence(timeout: 10))
      share.tap()
      let toFiles = app.descendants(matching: .any).matching(
        NSPredicate(
          format: "label IN %@", ["Save to Files", "保存到“文件”", "存储到“文件”", "存储到文件", "ファイルに保存"])
      ).firstMatch
      guard toFiles.waitForExistence(timeout: 12) else {
        print(app.debugDescription)
        XCTFail("No local save action")
        return
      }
      toFiles.tap()
      let local = app.otherElements.matching(
        NSPredicate(
          format: "identifier BEGINSWITH %@",
          "DOC.browsingRoot Source: com.apple.FileProvider.LocalStorage,")
      ).firstMatch
      guard local.waitForExistence(timeout: 8) else {
        print(app.debugDescription)
        XCTFail("No confirmed local destination")
        return
      }
      let save = app.buttons.matching(NSPredicate(format: "label IN %@", ["Save", "保存", "存储"]))
        .firstMatch
      XCTAssertTrue(save.waitForExistence(timeout: 5))
      save.tap()
      XCTAssertTrue(local.waitForNonExistence(timeout: 10))
      XCTAssertTrue(share.waitForExistence(timeout: 5))
      print("Local save dismissed")
      app.terminate()
      app.launch()
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      item.swipeLeft()
      app.buttons["删除"].firstMatch.tap()
      app.alerts.buttons["永久删除"].tap()
      XCTAssertTrue(item.waitForNonExistence(timeout: 8))
      app.terminate()
      app.launch()
      XCTAssertTrue(add.waitForExistence(timeout: 10))
      XCTAssertFalse(item.exists)
    }
  }
#endif
