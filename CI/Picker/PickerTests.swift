import XCTest

final class PickerTests: XCTestCase {
    @MainActor func testAfterCallback() {
        let app = XCUIApplication()
        for (input, expected) in [("missing","文件不可用"), ("malformed","无法解析"),
                                  ("unknown","未识别配对结构"), ("valid","保存并回读成功"),
                                  ("valid","保存并回读成功")] {
            app.launchEnvironment = ["LOCAL_FIXTURE":input]
            app.launch()
            defer { app.terminate() }
            let button = app.buttons["本地导入配对文件"]
            guard button.waitForExistence(timeout:12) else { XCTFail("Missing button"); continue }
            button.tap()
            let ok = app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@",expected)).firstMatch.waitForExistence(timeout:10)
            let trace = app.staticTexts["ImportTrace"]
            print("PickerLab isolated",input,ok,trace.exists ? trace.label.replacingOccurrences(of:"\n",with:" / ") : "no trace")
            XCTAssertTrue(ok, input)
        }
    }

    @MainActor func testSelection() {
        let app = XCUIApplication()
        app.launchArguments = ["seed"]
        app.launch()
        let save = app.buttons["Save"].firstMatch
        if !save.waitForExistence(timeout:12) {
            let local = app.staticTexts["On My iPhone"].firstMatch
            if local.exists && local.isHittable { local.tap() }
        }
        print("PickerLab export",app.buttons.allElementsBoundByAccessibilityElement.map { $0.label })
        guard save.waitForExistence(timeout:8) && save.isEnabled else { return XCTFail("Save unavailable") }
        save.tap()
        guard app.staticTexts["Export completed"].waitForExistence(timeout:15) else { return XCTFail("No export receipt") }
        print("PickerLab export completed")
        app.terminate()
        app.launchArguments = []
        let cases = [("Cancel","已取消"), ("ArcaFixture","未识别配对结构"),
                     ("BetaFixture","保存并回读成功"), ("BetaFixture","保存并回读成功")]
        for (name, expected) in cases {
            app.launch()
            defer { app.terminate() }
            let button = app.buttons["本地导入配对文件"]
            guard button.waitForExistence(timeout:12) else { XCTFail("Missing import button"); continue }
            button.tap()
            let item = app.descendants(matching:.any).matching(
                NSPredicate(format:"label CONTAINS %@",name == "Cancel" ? "ArcaFixture" : name)).firstMatch
            for label in ["Continue","Browse","On My iPhone"] {
                if item.waitForExistence(timeout:3) { break }
                let next = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@",label)).firstMatch
                if next.exists && next.isHittable { next.tap() }
            }
            let resume = app.buttons["继续选择"].firstMatch
            if resume.exists && resume.isHittable { resume.tap() }
            if name == "Cancel" {
                if let cancel = app.buttons.matching(identifier:"Cancel").allElementsBoundByAccessibilityElement.last(where: { $0.isHittable }) {
                    cancel.tap()
                } else {
                    let top = app.coordinate(withNormalizedOffset: CGVector(dx:0.5,dy:0.10))
                    top.press(forDuration:0.1,thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.94)))
                }
            } else {
                guard item.waitForExistence(timeout:8) else { XCTFail("Missing fixture " + name); continue }
                if resume.exists && resume.isHittable { resume.tap() }
                item.tap()
                let open = app.buttons["Open"].firstMatch
                if open.waitForExistence(timeout:3) {
                    print("PickerLab Open",name,open.isEnabled,open.isHittable)
                    if open.isEnabled && open.isHittable { open.tap() }
                }
            }
            let result = app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@",expected)).firstMatch
            let ok = result.waitForExistence(timeout:10)
            let trace = app.staticTexts["ImportTrace"]
            print("PickerLab",name,ok,trace.exists ? trace.label.replacingOccurrences(of:"\n",with:" / ") : "no trace")
            if !ok {
                print("PickerLab actions",app.buttons.allElementsBoundByAccessibilityElement.map { $0.label })
                XCTFail("Unexpected import status " + name)
            }
        }
    }
}
