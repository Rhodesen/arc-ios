import XCTest

final class PickerTests: XCTestCase {
    @MainActor func testSelectPlist() {
        let app = XCUIApplication()
        app.launch()
        let button = app.buttons["本地导入配对文件"]
        guard button.waitForExistence(timeout: 12) else { return XCTFail("Missing import button") }
        button.tap()
        let item = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "ArcaFixture")).firstMatch
        for name in ["Continue", "Browse", "On My iPhone", "Arca Transport Lab", "TransportLab"] {
            if item.waitForExistence(timeout: 5) { break }
            let next = app.descendants(matching: .any).matching(
                NSPredicate(format: "label == %@", name)).firstMatch
            if next.exists && next.isHittable { next.tap() }
        }
        guard item.waitForExistence(timeout: 15) else {
            print("Picker labels", app.staticTexts.allElementsBoundByAccessibilityElement.map { $0.label })
            return XCTFail("Synthetic document not visible")
        }
        print("Fixture enabled", item.isEnabled, "hittable", item.isHittable)
        item.tap()
        let read = app.staticTexts["已读取 plist，未识别配对格式"]
        if !read.waitForExistence(timeout: 6) {
            print("After tap", app.buttons.allElementsBoundByAccessibilityElement.map { $0.label })
            print("Status", app.staticTexts.allElementsBoundByAccessibilityElement.map { $0.label })
            XCTFail("Single tap did not return the expected read result")
        }
    }
}
