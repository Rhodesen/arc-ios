import XCTest

final class PickerTests: XCTestCase {
    @MainActor func testRealSelection() throws {
        let app = XCUIApplication()
        let source = XCUIApplication(bundleIdentifier:"org.example.FixtureSource")
        // The source creates the entire directory on first launch.
        source.launchArguments = ["Sample.plist"]
        source.launch()
        guard source.staticTexts["Fixtures ready"].waitForExistence(timeout:60) else { return XCTFail("Source failed") }
        source.terminate()
        app.launch()
        #if LAB
        let names = ["Sample.plist","Sample.plist","Mobile.mobiledevicepairing","Broken.xml"]
        #else
        let names = ["Sample.plist","Sample.plist","Example.txt","Example.txt"]
        #endif
        for name in names {
            #if LAB
            let button = app.buttons["本地导入配对文件"]
            #else
            let button = app.buttons["Import"]
            #endif
            guard button.waitForExistence(timeout:60) else { return XCTFail("Missing import") }
            if !button.isHittable { app.swipeDown() }
            guard button.isHittable else { return XCTFail("Import control offscreen") }
            sleep(2)
            button.tap()
            #if LAB
            XCTAssertFalse(app.staticTexts["LocalFilename"].exists)
            #endif
            let item = app.descendants(matching:.any).matching(
                NSPredicate(format:"label BEGINSWITH %@ AND label CONTAINS 'bytes'", name.components(separatedBy:".")[0])).firstMatch
            let browse = app.buttons["Browse"].firstMatch
            _ = browse.waitForExistence(timeout:35)
            for label in ["FixtureSource","Continue","Browse","On My iPhone","FixtureSource","Browse","On My iPhone","FixtureSource"] {
                if item.waitForExistence(timeout:4) && item.isHittable { break }
                let next = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@",label)).firstMatch
                if next.exists && next.isHittable { next.tap() }
            }
            guard item.waitForExistence(timeout:12), item.isHittable, item.isEnabled else {
                print("PickerLab buttons",app.buttons.allElementsBoundByAccessibilityElement.map { $0.label })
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
            var expected = "didPickDocumentsAt · " + name + " · " + String(Samples.data(name).count) + " bytes · match"
            #if PARSE
            expected += name == "Example.txt" ? " · 无法解析 XML 或二进制 plist" : " · RPPairing"
            #endif
            #if STORE
            if name == "Sample.plist" { expected += " · verified" }
            #endif
            #if LAB
            let outcome = name == "Broken.xml" ? "无法解析 XML 或二进制 plist" : "保存并回读成功"
            let result = app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@",outcome)).firstMatch
            let done = result.waitForExistence(timeout:90)
            let current = app.staticTexts["LocalFilename"]
            let ok = done && current.exists && current.label == name && result.isHittable && !item.exists
                && result.label.contains("已收到文件回调") && result.label.contains("读取成功 · " + String(Samples.data(name).count) + " 字节")
                && (name == "Broken.xml" || result.label.contains("RPPairing"))
            print("PickerLab checks",done,current.exists,current.exists && current.label == name,result.exists && result.isHittable,!item.exists)
            print("PickerLab integrated",name,ok)
            #else
            let result = app.staticTexts[expected]
            let ok = result.waitForExistence(timeout:15) && result.isHittable && !item.exists
            print("PickerLab verified",expected,ok)
            #endif
            if !ok {
                print("PickerLab visible", app.staticTexts.allElementsBoundByAccessibilityElement.map { $0.label })
                print("PickerLab actions", app.buttons.allElementsBoundByAccessibilityElement.map { $0.label })
                XCTFail("No visible byte match after selection")
                let cancel = app.buttons.matching(identifier:"Cancel").allElementsBoundByAccessibilityElement.last(where: { $0.isHittable }) ?? app.buttons["Cancel"].firstMatch
                if cancel.exists && cancel.isHittable { cancel.tap() }
            }
        }
        #if LAB
        // A failed import must leave the last valid record intact across processes.
        app.terminate()
        app.launch()
        let state = app.staticTexts["PairingState"]
        XCTAssertTrue(state.waitForExistence(timeout:60))
        for phase in ["relaunch","foreground"] {
            if phase == "foreground" {
                XCUIDevice.shared.press(.home)
                app.activate()
            }
            let loaded = app.staticTexts.matching(NSPredicate(format:
                "identifier == 'PairingState' AND label CONTAINS '已有配对记录' AND label CONTAINS '已保存' AND label CONTAINS '已加载' AND label CONTAINS '未认证' AND label CONTAINS '未连接'")).firstMatch
            let restored = loaded.waitForExistence(timeout:60)
            print("PickerLab restore",phase,restored)
            XCTAssertTrue(restored)
            XCTAssertFalse(app.staticTexts["LocalFilename"].exists)
        }
        #endif
    }
    #if LAB
    @MainActor func testOpenIn() {
        let app = XCUIApplication()
        let files = XCUIApplication(bundleIdentifier:"com.apple.DocumentsApp")
        func element(_ label: String) -> XCUIElement {
            files.descendants(matching:.any).matching(NSPredicate(format:"label ==[c] %@",label)).firstMatch
        }
        func describe(_ step: String) {
            print("PickerLab", step, files.buttons.allElementsBoundByAccessibilityElement.map { $0.label })
            print("PickerLab labels",files.staticTexts.allElementsBoundByAccessibilityElement.map { $0.label })
        }
        app.launch()
        files.launch()
        for (index,name) in ["Mobile","Sample","Mirror"].enumerated() {
            if index == 1 { app.terminate() }
            if index > 0 { files.activate() }
            let item = files.descendants(matching:.any).matching(
                NSPredicate(format:"label BEGINSWITH %@ AND label CONTAINS 'bytes'",name)).firstMatch
            for label in ["Continue","Browse","On My iPhone","FixtureSource","Browse","On My iPhone","FixtureSource"] {
                if item.waitForExistence(timeout:3) && item.isHittable { break }
                let entry = element(label)
                if entry.exists && entry.isHittable { entry.tap() }
            }
            guard item.waitForExistence(timeout:10), item.isHittable else {
                describe("files")
                return XCTFail("Missing document in Files")
            }
            item.press(forDuration:1.2)
            let open = files.descendants(matching:.any).matching(NSPredicate(format:"label BEGINSWITH[c] 'Open With'")).firstMatch
            guard open.waitForExistence(timeout:8) else {
                describe("menu")
                return XCTFail("No Open With menu")
            }
            open.tap()
            let target = files.descendants(matching:.any).matching(
                NSPredicate(format:"label CONTAINS[c] 'Arca' OR label CONTAINS[c] 'TransportLab'")).firstMatch
            if !target.waitForExistence(timeout:6) {
                let more = element("More")
                if more.exists && more.isHittable { more.tap() }
            }
            guard target.waitForExistence(timeout:6),target.isHittable else {
                describe("choices")
                return XCTFail("Cannot select Arca")
            }
            print("PickerLab handler",target.label)
            target.tap()
            if !app.wait(for:.runningForeground,timeout:10) {
                print("PickerLab transition",app.state.rawValue,files.state.rawValue)
                if files.state == .runningForeground { describe("after tap") }
                for host in [files, XCUIApplication(bundleIdentifier:"com.apple.springboard")] {
                    if host.state != .runningForeground { continue }
                    let accept = host.alerts.buttons.matching(NSPredicate(format:"label IN %@",["Allow","Open","Just Once"])).firstMatch
                    if accept.exists && accept.isHittable { accept.tap() }
                }
            }
            guard app.wait(for:.runningForeground,timeout:90) else {
                XCTFail("Did not launch Lab")
                continue
            }
            let confirmation = app.buttons[index == 2 ? "取消导入" : "确认导入"]
            if !confirmation.waitForExistence(timeout:5) {
                for host in [app, XCUIApplication(bundleIdentifier:"com.apple.springboard")] {
                    let allow = host.alerts.buttons["Allow"].firstMatch
                    if allow.exists && allow.isHittable { allow.tap() }
                }
            }
            guard confirmation.waitForExistence(timeout:45) else {
                let trace = app.staticTexts["ImportTrace"]
                print("PickerLab missing",index,trace.exists ? trace.label : "no scene UI",app.buttons.allElementsBoundByAccessibilityElement.map { $0.label })
                XCTFail("No pending file")
                continue
            }
            let trace = app.staticTexts["ImportTrace"]
            XCTAssertTrue(trace.label.contains(index == 1 ? "冷启动" : "已运行"))
            confirmation.tap()
            let expected = index == 2 ? "已取消" : "保存并回读成功"
            let ok = app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@",expected)).firstMatch.waitForExistence(timeout:15)
            print("PickerLab external",index,name,ok,trace.label.replacingOccurrences(of:"\n",with:" / "))
            XCTAssertTrue(ok)
        }
    }
    #endif
}
