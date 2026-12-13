import XCTest

final class PickerTests: XCTestCase {
    @MainActor func testSelectionMatrix() {
        for mode in ["control","D7","default","plain","D7again","control2"] {
            let app = XCUIApplication()
            app.launchArguments = mode.hasPrefix("control") ? ["control",mode] : [mode]
            app.launch()
            let button = app.buttons["本地导入配对文件"]
            guard button.waitForExistence(timeout: 12) else { XCTFail("Missing import button"); continue }
            button.tap()
            let name = "ArcaFixture"
            let item = app.descendants(matching: .any).matching(
                NSPredicate(format: "label CONTAINS %@", name)).firstMatch
            for label in ["Continue", "Browse", "On My iPhone"] {
                if item.waitForExistence(timeout: 3) { break }
                let next = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@",label)).firstMatch
                if next.exists && next.isHittable { next.tap() }
            }
            guard item.waitForExistence(timeout: 8) else { XCTFail("Missing fixture " + mode); continue }
            print("PickerLab",mode,item.elementType.rawValue,item.frame,item.isEnabled,item.isHittable)
            sleep(2)
            item.tap()
            sleep(3)
            if item.exists && item.isHittable {
                print("PickerLab",mode,"still visible, retry icon")
                item.coordinate(withNormalizedOffset: CGVector(dx:0.5,dy:0.3)).tap()
                sleep(2)
            }
            let labels = app.staticTexts.allElementsBoundByAccessibilityElement.map { $0.label }
            print("PickerLab",mode,"returned",app.buttons["callback"].exists,"status",labels.filter { $0.contains("文件") || $0.contains("plist") || $0.contains("副本") || $0.contains("选择") })
            if item.exists && item.isHittable { XCTFail("No return " + mode) }
            app.terminate()
        }
    }
}
