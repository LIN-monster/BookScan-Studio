#if targetEnvironment(simulator)
  import XCTest

  final class FinishTests: XCTestCase {
    @MainActor func testFinishWhileSaving() throws { try verifyFinish(failure: false) }
    @MainActor func testFinishDoesNotHideFailure() throws { try verifyFinish(failure: true) }

    @MainActor func testTerminateDuringPendingFinish() throws {
      try verifyFinish(failure: false, terminate: true)
    }

    @MainActor private func verifyFinish(failure: Bool, terminate: Bool = false) throws {
      continueAfterFailure = false
      let app = XCUIApplication()
      app.launchArguments =
        ["-delayedCapture", "-syntheticSpread"] + (failure ? ["-invalidCapture"] : [])
      app.launch()
      let title = "Finish-" + String(UUID().uuidString.prefix(6))
      let add = app.buttons["新建书籍"]
      XCTAssertTrue(add.waitForExistence(timeout: 15))
      add.tap()
      let field = app.textFields["书名"]
      field.tap()
      field.typeText(title)
      app.buttons["创建"].tap()
      let item = app.staticTexts[title]
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      item.tap()
      let scan = app.buttons["scan"]
      XCTAssertTrue(scan.waitForExistence(timeout: 8))
      scan.tap()
      let shutter = app.buttons["手动拍摄"]
      XCTAssertTrue(shutter.wait(for: \.isEnabled, toEqual: true, timeout: 8))
      shutter.tap()
      XCTAssertTrue(app.staticTexts["正在保存"].waitForExistence(timeout: 3))
      app.buttons["完成"].tap()
      XCTAssertTrue(app.staticTexts["正在保存 1 张，保存后返回"].waitForExistence(timeout: 2))
      XCTAssertFalse(shutter.isEnabled)
      XCTAssertTrue(app.staticTexts["已保存 1 张"].exists)
      if failure {
        let pending = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        pending.name = "PendingFinish"
        pending.lifetime = .keepAlways
        self.add(pending)
        let warning = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "保存未确认"))
          .firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 10))
        let failed = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        failed.name = "Unconfirmed"
        failed.lifetime = .keepAlways
        self.add(failed)
        XCTAssertTrue(app.staticTexts["已保存 1 张"].exists)
        XCTAssertFalse(shutter.isEnabled)
        app.buttons["完成"].tap()
      }
      let export = app.buttons["exportPDF"]
      if terminate {
        XCTAssertFalse(app.buttons["完成"].isEnabled)
      } else if failure {
        XCTAssertTrue(app.buttons["核对未保存的拍摄"].waitForExistence(timeout: 8))
        XCTAssertFalse(export.isEnabled)
      } else {
        // A covered SwiftUI button can be enabled while the camera still owns the screen.
        XCTAssertTrue(shutter.waitForNonExistence(timeout: 8))
        XCTAssertTrue(export.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(export.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        export.tap()
        XCTAssertTrue(app.buttons["generatePDF"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["generatePDF"].label, "生成普通 PDF · 2 页")
      }
      app.terminate()
      app.launch()
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      item.tap()
      if failure || terminate {
        XCTAssertTrue(app.buttons["原图 · 1"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["核对未保存的拍摄"].waitForExistence(timeout: 8))
        XCTAssertFalse(export.isEnabled)
      } else {
        XCTAssertTrue(app.buttons["原图 · 2"].waitForExistence(timeout: 8))
      }
    }
  }
#endif
