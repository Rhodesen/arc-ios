import XCTest

final class PickerTests: XCTestCase {
    @MainActor func testRealSelection() throws {
        let app = XCUIApplication()
        // Give each document an independent Files transaction and completion.
        for file in ["Example.txt","Sample.plist"] {
            app.launchArguments = ["seed"]
            app.launchEnvironment = ["SAMPLE_NAME":file]
            app.launch()
            let save = app.buttons["Save"].firstMatch
            guard save.waitForExistence(timeout:20), save.isEnabled else { return XCTFail("Save not available") }
            save.tap()
            guard app.staticTexts["Export completed"].waitForExistence(timeout:20) else { return XCTFail("Files export failed") }
            app.terminate()
        }
        app.launchEnvironment = [:]
        app.launchArguments = []
        app.launch()
        for name in ["Sample.plist","Sample.plist","Example.txt","Example.txt"] {
            let button = app.buttons["Import"]
            guard button.waitForExistence(timeout:12), button.isHittable else { return XCTFail("Missing import") }
            sleep(2)
            button.tap()
            let item = app.descendants(matching:.any).matching(
                NSPredicate(format:"label BEGINSWITH %@", name.components(separatedBy:".")[0])).firstMatch
            for label in ["Continue","Browse","On My iPhone"] {
                if item.waitForExistence(timeout:4) { break }
                let next = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@",label)).firstMatch
                if next.exists && next.isHittable { next.tap() }
            }
            guard item.waitForExistence(timeout:12), item.isHittable, item.isEnabled else {
                print("PickerLab missing", app.staticTexts.allElementsBoundByAccessibilityElement.map { $0.label })
                return XCTFail("Fixture not selectable")
            }
            print("PickerLab selecting",item.label,item.frame)
            // Wait until the grid has stopped moving and hit the icon, not the label.
            let initial = item.frame
            sleep(2)
            XCTAssertEqual(initial, item.frame)
            print("PickerLab tap", Date().timeIntervalSince1970)
            item.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.30)).tap()
            let result = app.staticTexts["didPickDocumentsAt · " + name + " · 16 bytes · match"]
            let ok = result.waitForExistence(timeout:15) && result.isHittable && !item.exists
            print("PickerLab verified",name,ok)
            if !ok {
                print("PickerLab visible", app.staticTexts.allElementsBoundByAccessibilityElement.map { $0.label })
                print("PickerLab actions", app.buttons.allElementsBoundByAccessibilityElement.map { $0.label })
                XCTFail("No visible byte match after selection")
                let cancel = app.buttons["Cancel"].firstMatch
                if cancel.exists && cancel.isHittable { cancel.tap() }
            }
        }
    }
}
