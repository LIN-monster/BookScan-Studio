#if targetEnvironment(simulator)
  import XCTest

  final class WorkflowTests: XCTestCase {
    @MainActor func testAccessibleWorkflowAndCancel() throws {
      let app = XCUIApplication()
      app.resetAuthorizationStatus(for: .camera)
      app.launchArguments = ["-numberedSpreads", "-longFixture"]
      app.launch()
      let title = "Audit-" + String(UUID().uuidString.prefix(6))
      let add = app.buttons["新建书籍"]
      XCTAssertTrue(add.waitForExistence(timeout: 20))
      add.tap()
      let field = app.textFields["书名"]
      field.tap()
      field.typeText(title)
      app.buttons["创建"].tap()
      let item = app.staticTexts[title]
      XCTAssertTrue(item.waitForExistence(timeout: 15))
      try audit(app, "Library")
      item.tap()
      let scan = app.buttons["scan"]
      XCTAssertTrue(scan.waitForExistence(timeout: 8))
      try audit(app, "Organize")
      scan.tap()
      XCTAssertTrue(app.buttons["手动拍摄"].waitForExistence(timeout: 8))
      XCTAssertTrue(app.buttons["暂停"].isHittable)
      let permission = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
      if permission.waitForExistence(timeout: 2) {
        permission.buttons.matching(
          NSPredicate(format: "label IN %@", ["不允许", "Don’t Allow", "Don't Allow", "許可しない"])
        ).firstMatch.tap()
      }
      XCTAssertTrue(app.buttons["打开系统设置"].waitForExistence(timeout: 5))
      try audit(app, "Camera")
      app.buttons["完成"].tap()
      app.buttons["exportPDF"].tap()
      let generate = app.buttons["generatePDF"]
      XCTAssertTrue(generate.waitForExistence(timeout: 8))
      XCTAssertEqual(generate.label, "生成普通 PDF · 24 页")
      app.buttons["split"].tap()
      app.buttons["ocrPDF"].tap()
      XCTAssertEqual(generate.label, "生成可搜索 PDF · 48 页")
      XCTAssertTrue(app.buttons["split"].isSelected)
      XCTAssertTrue(app.buttons["ocrPDF"].isSelected)
      try audit(app, "Settings")
      generate.tap()
      let cancel = app.buttons["cancelExport"]
      XCTAssertTrue(cancel.waitForExistence(timeout: 5))
      snapshot("Progress")
      cancel.tap()
      XCTAssertTrue(app.staticTexts["已取消，已保存的照片会保留"].waitForExistence(timeout: 15))
      XCTAssertFalse(app.buttons["分享"].exists)
      snapshot("Cancelled")
      app.buttons["plainPDF"].tap()
      XCTAssertEqual(generate.label, "生成普通 PDF · 48 页")
      generate.tap()
      XCTAssertTrue(app.buttons["阅读 PDF"].waitForExistence(timeout: 75))
      try audit(app, "Result")
      app.buttons["返回书架"].tap()
      XCTAssertTrue(add.waitForExistence(timeout: 8))
      app.buttons["继续拍摄 · \(title)"].tap()
      XCTAssertTrue(app.buttons["手动拍摄"].waitForExistence(timeout: 8))
      app.buttons["完成"].tap()
      app.buttons["exports"].tap()
      XCTAssertTrue(app.buttons["openPDF"].firstMatch.waitForExistence(timeout: 8))
      XCTAssertEqual(app.buttons.matching(identifier: "openPDF").count, 1)
    }

    @MainActor private func audit(_ app: XCUIApplication, _ name: String) throws {
      snapshot(name)
      try app.performAccessibilityAudit(for: [
        .sufficientElementDescription, .trait, .hitRegion, .textClipped,
      ])
    }
    @MainActor private func snapshot(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
  }
#endif
