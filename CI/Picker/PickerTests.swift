import XCTest

final class PickerTests: XCTestCase {
    @MainActor func testSelection() {
        let app = XCUIApplication()
        app.launch()
        let button = app.buttons["本地导入配对文件"]
        let cases = [("ArcaFixture","未识别配对结构"), ("Cancel","已取消"),
                     ("BetaFixture","保存并回读成功"), ("BetaFixture","保存并回读成功")]
        for (name, expected) in cases {
            guard button.waitForExistence(timeout: 12) else { return XCTFail("Missing import button") }
            button.tap()
            if name == "Cancel" {
                let cancel = app.buttons["Cancel"].firstMatch
                guard cancel.waitForExistence(timeout:10) else { return XCTFail("Missing Cancel") }
                cancel.tap()
            } else {
                let item = app.descendants(matching: .any).matching(
                    NSPredicate(format:"label CONTAINS %@",name)).firstMatch
                for label in ["Continue","Browse","On My iPhone"] {
                    if item.waitForExistence(timeout:3) { break }
                    let next = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@",label)).firstMatch
                    if next.exists && next.isHittable { next.tap() }
                }
                guard item.waitForExistence(timeout:8) else { return XCTFail("Missing fixture") }
                item.tap()
                let open = app.buttons.matching(NSPredicate(format:"label IN %@", ["Open","Done","Choose"])).firstMatch
                if open.waitForExistence(timeout:3) && open.isEnabled { open.tap() }
            }
            let result = app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@",expected)).firstMatch
            let ok = result.waitForExistence(timeout:10)
            print("PickerLab",name,ok,app.staticTexts["ImportTrace"].label)
            if !ok {
                print("PickerLab actions",app.buttons.allElementsBoundByAccessibilityElement.map { $0.label })
                XCTFail("Unexpected import status")
                let cancel = app.buttons["Cancel"].firstMatch
                if cancel.exists && cancel.isHittable { cancel.tap() }
            }
        }
    }
}
