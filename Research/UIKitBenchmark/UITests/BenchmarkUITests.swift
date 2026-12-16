import XCTest

final class BenchmarkUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - Suite A: Liquid Glass & Honest Fallback

    func testSuiteA_LiquidGlassAndFallbackInteraction() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-benchmark-tab", "0"]
        app.launch()

        let banner = app.staticTexts["benchmark.glassModeTitle"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10), "Glass capability banner must appear")

        // Strict OS-version-aware runtime assertion (prevents silent wrong fallback on iOS 26+)
        let osMajor = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #if compiler(>=6.2)
        if osMajor >= 26 {
            XCTAssertTrue(
                banner.label.contains("Native Liquid Glass Active") || banner.label.contains("Reduce Transparency"),
                "On iOS 26+ with SDK 26+, banner must confirm native Liquid Glass (got: \(banner.label))"
            )
        } else {
            XCTAssertTrue(
                banner.label.contains("Native UIKit Fallback") || banner.label.contains("Reduce Transparency"),
                "On iOS < 26, banner must confirm honest native fallback (got: \(banner.label))"
            )
        }
        #else
        XCTAssertTrue(
            banner.label.contains("Native UIKit Fallback") || banner.label.contains("Reduce Transparency"),
            "When compiled with Pre-iOS 26 SDK, banner must confirm honest fallback (got: \(banner.label))"
        )
        #endif

        // 1. UIGlassContainerEffect merge toggle
        let mergeButton = app.buttons["suiteA.mergeButton"]
        XCTAssertTrue(mergeButton.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(mergeButton.frame.height, 44.0, "Touch target must be >= 44 pt")
        mergeButton.tap()

        let status = app.staticTexts["suiteA.morphStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 3))
        XCTAssertTrue(status.label.contains("Merged"), "Expected merged glass cluster state, got: \(status.label)")

        // 2. UIGlassEffect.isInteractive toggle
        let interactiveBtn = app.buttons["suiteA.interactiveButton"]
        XCTAssertTrue(interactiveBtn.waitForExistence(timeout: 4))
        XCTAssertGreaterThanOrEqual(interactiveBtn.frame.height, 44.0)
        interactiveBtn.tap()
        XCTAssertTrue(status.label.contains("isInteractive = false"), "Expected isInteractive toggle feedback, got: \(status.label)")

        // 3. Native glass preset buttons (.prominentGlass / .glass / .clearGlass or fallback)
        for (btnID, expectedTitle) in [
            ("suiteA.btnProminent", "Prominent Glass"),
            ("suiteA.btnRegular", "Regular Glass"),
            ("suiteA.btnClear", "Clear Glass"),
        ] {
            let btn = app.buttons[btnID]
            if !btn.isHittable { app.swipeUp() }
            XCTAssertTrue(btn.waitForExistence(timeout: 4), "Missing glass button \(btnID)")
            XCTAssertGreaterThanOrEqual(btn.frame.height, 44.0, "\(btnID) touch target must be >= 44 pt")
            btn.tap()
        }

        // 4. Floating control bar stays mounted & non-overlapping with tab bar; Top button scrolls back
        let floatingBar = app.otherElements["suiteA.floatingControlBar"]
        XCTAssertTrue(floatingBar.exists, "Floating control bar must remain mounted")
        let tabBar = app.tabBars.firstMatch
        if tabBar.exists {
            XCTAssertLessThanOrEqual(floatingBar.frame.maxY, tabBar.frame.minY + 2.0, "Floating bar must not overlap tab bar")
        }

        app.swipeUp()
        let floatTop = app.buttons["suiteA.floatTop"]
        XCTAssertTrue(floatTop.waitForExistence(timeout: 4))
        floatTop.tap()
        XCTAssertTrue(banner.waitForExistence(timeout: 5), "Floating Top button should return scroll view to top banner")
    }

    // MARK: - Suite B: Native Components, Diffable Data Source, Search, Menu & TabBar

    func testSuiteB_NativeComponentsDiffableAndNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-benchmark-tab", "1"]
        app.launch()

        // 1. Verify direct UITabBarController tab navigation
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 8))
        tabBar.buttons["Motion"].tap()
        XCTAssertTrue(app.buttons["suiteC.sheetButton"].waitForExistence(timeout: 5), "Tab switch to Motion must work")
        tabBar.buttons["Components"].tap()

        let segmented = app.segmentedControls["suiteB.modeControl"]
        XCTAssertTrue(segmented.waitForExistence(timeout: 8))

        // 2. UICollectionView diffable cell push/pop
        let cvNavCell = app.cells["suiteB.cv.cell.nav"]
        XCTAssertTrue(cvNavCell.waitForExistence(timeout: 5), "CollectionView diffable cell should exist")
        cvNavCell.tap()
        XCTAssertTrue(app.staticTexts["suiteB.detailSubtitle"].waitForExistence(timeout: 5), "Pushed navigation detail must appear")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(segmented.waitForExistence(timeout: 5))

        // 3. UIMenu filter ("Pinned Only" -> hides unpinned TableView item -> restore "All Components")
        let filterMenu = app.navigationBars.buttons["suiteB.filterMenu"]
        XCTAssertTrue(filterMenu.waitForExistence(timeout: 5))
        filterMenu.tap()
        let pinnedOnlyAction = app.buttons["Pinned Only"]
        XCTAssertTrue(pinnedOnlyAction.waitForExistence(timeout: 4), "UIMenu Pinned Only action must appear")
        pinnedOnlyAction.tap()
        XCTAssertTrue(app.cells["suiteB.cv.cell.nav"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.cells["suiteB.cv.cell.tv"].exists, "Unpinned item should be filtered out by Pinned Only")

        filterMenu.tap()
        let allAction = app.buttons["All Components"]
        XCTAssertTrue(allAction.waitForExistence(timeout: 4))
        allAction.tap()
        XCTAssertTrue(app.cells["suiteB.cv.cell.tv"].waitForExistence(timeout: 4))

        // 4. UISearchController filtering (handles both iOS 16-25 Cancel text button & iOS 26 Close/Clear icon button)
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 5), "UISearchController search field must exist")
        searchField.tap()
        searchField.typeText("Table")
        XCTAssertTrue(app.cells["suiteB.cv.cell.tv"].waitForExistence(timeout: 4), "Search must keep matching TableView row")
        XCTAssertFalse(app.cells["suiteB.cv.cell.nav"].exists, "Search must hide non-matching Navigation row")

        let clearButton = searchField.buttons["Clear text"]
        if clearButton.exists && clearButton.isHittable {
            clearButton.tap()
        }
        let dismissCandidates = [
            app.buttons["Cancel"],
            app.buttons["Close"],
            app.buttons["xmark"],
            app.navigationBars.buttons["Cancel"],
            app.navigationBars.buttons["Close"],
        ]
        var dismissed = false
        for candidate in dismissCandidates where candidate.exists && candidate.isHittable {
            candidate.tap()
            dismissed = true
            break
        }
        if !dismissed && !app.cells["suiteB.cv.cell.nav"].exists {
            // Fallback: clear typed characters directly if search dismiss icon uses a different system label
            searchField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6))
        }
        XCTAssertTrue(app.cells["suiteB.cv.cell.nav"].waitForExistence(timeout: 5), "Clearing search must restore all rows")

        // 5. Long-press UIContextMenuInteraction -> Pin -> verify reconfigureItems updates row text
        let tvCVCell = app.cells["suiteB.cv.cell.tv"]
        XCTAssertTrue(tvCVCell.waitForExistence(timeout: 4))
        tvCVCell.press(forDuration: 1.0)
        let pinAction = app.buttons["Pin"]
        if pinAction.waitForExistence(timeout: 4) {
            pinAction.tap()
            let pinnedText = tvCVCell.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Pinned'")).firstMatch
            XCTAssertTrue(pinnedText.waitForExistence(timeout: 4), "Context menu Pin must reconfigure cell title")
        }

        // 6. Switch to UITableView diffable mode -> tap row -> push/pop
        segmented.buttons["TableView"].tap()
        let tvCell = app.cells["suiteB.tv.cell.tv"]
        XCTAssertTrue(tvCell.waitForExistence(timeout: 5), "TableView diffable cell should appear after segment switch")
        tvCell.tap()
        XCTAssertTrue(app.staticTexts["suiteB.detailSubtitle"].waitForExistence(timeout: 5), "TableView push detail must appear")
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    // MARK: - Suite C: Motion, Native Transitions, PropertyAnimator & Carousel Scroll

    func testSuiteC_MotionTransitionsAndAnimator() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-benchmark-tab", "2"]
        app.launch()

        // 1. Native Zoom / Detail transition presentation & dismissal
        let zoomBtn = app.buttons["suiteC.zoomButton"]
        XCTAssertTrue(zoomBtn.waitForExistence(timeout: 8))
        zoomBtn.tap()
        XCTAssertTrue(app.staticTexts["suiteC.modalTitle"].waitForExistence(timeout: 5), "Zoom transition modal must appear")
        app.buttons["suiteC.modalDismiss"].tap()
        XCTAssertTrue(zoomBtn.waitForExistence(timeout: 5))

        // 2. Native UISheetPresentationController detent sheet presentation & dismissal
        let sheetBtn = app.buttons["suiteC.sheetButton"]
        XCTAssertTrue(sheetBtn.waitForExistence(timeout: 5))
        sheetBtn.tap()
        XCTAssertTrue(app.staticTexts["suiteC.modalTitle"].waitForExistence(timeout: 5), "Sheet detent modal must appear")
        app.buttons["suiteC.modalDismiss"].tap()
        XCTAssertTrue(sheetBtn.waitForExistence(timeout: 5))

        // 3. UIViewPropertyAnimator toggle + status verification + pan gesture drag
        let scrubStatus = app.staticTexts["suiteC.scrubStatus"]
        XCTAssertTrue(scrubStatus.waitForExistence(timeout: 5))
        let initialScrubText = scrubStatus.label

        let animateBtn = app.buttons["suiteC.animateToggle"]
        XCTAssertTrue(animateBtn.exists)
        animateBtn.tap()
        let changedPred = NSPredicate(format: "label != %@", initialScrubText)
        let exp = expectation(for: changedPred, evaluatedWith: scrubStatus)
        wait(for: [exp], timeout: 4.0)

        let knob = app.otherElements["suiteC.scrubKnob"]
        if knob.exists && knob.isHittable {
            let start = knob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let target = knob.coordinate(withNormalizedOffset: CGVector(dx: -2.0, dy: 0.5))
            start.press(forDuration: 0.1, thenDragTo: target)
        }

        // 4. Horizontal UIScrollView carousel deceleration swipe
        let carousel = app.scrollViews["suiteC.carouselScrollView"]
        if !carousel.isHittable { app.swipeUp() }
        XCTAssertTrue(carousel.waitForExistence(timeout: 5))
        let carouselStatus = app.staticTexts["suiteC.carouselStatus"]
        XCTAssertTrue(carouselStatus.exists)
        carousel.swipeLeft()
        let pageChanged = NSPredicate(format: "label != 'Carousel page: 1 / 4'")
        let pageExp = expectation(for: pageChanged, evaluatedWith: carouselStatus)
        wait(for: [pageExp], timeout: 4.0)

        // 5. Dynamic expandable state card
        let expandBtn = app.buttons["suiteC.expandToggle"]
        if !expandBtn.isHittable { app.swipeUp() }
        XCTAssertTrue(expandBtn.waitForExistence(timeout: 5))
        expandBtn.tap()
        XCTAssertTrue(app.staticTexts["suiteC.expandDetail"].waitForExistence(timeout: 4))
    }

    // MARK: - Suite D: Visual Quality, Safe Area, Light/Dark & Dynamic Type AX

    func testSuiteD_VisualQualityMetricsAndAppearance() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-benchmark-tab", "3"]
        app.launch()

        let metrics = app.staticTexts["suiteD.metricsReadout"]
        XCTAssertTrue(metrics.waitForExistence(timeout: 8))
        XCTAssertTrue(metrics.label.contains("SafeAreaInsets"), "SafeAreaInsets telemetry must be populated")
        XCTAssertTrue(metrics.label.contains("Viewport:"), "Viewport dimensions must be populated")

        // Strict Light/Dark verification (no weak fallback)
        let appearance = app.segmentedControls["suiteD.appearanceControl"]
        XCTAssertTrue(appearance.exists)
        appearance.buttons["Dark"].tap()
        let darkPred = NSPredicate(format: "label CONTAINS 'Style: dark'")
        wait(for: [expectation(for: darkPred, evaluatedWith: metrics)], timeout: 4.0)

        appearance.buttons["Light"].tap()
        let lightPred = NSPredicate(format: "label CONTAINS 'Style: light'")
        wait(for: [expectation(for: lightPred, evaluatedWith: metrics)], timeout: 4.0)

        // VoiceOver grouped accessibility card & zero horizontal clipping
        // Because voiceOverCard has isAccessibilityElement = true, UIKit intentionally collapses its child labels
        // and exposes the dynamic readout on voiceOverCard.accessibilityValue.
        let voCard = app.otherElements["suiteD.voiceOverCard"]
        for _ in 0..<3 where !voCard.exists || !voCard.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(voCard.waitForExistence(timeout: 5), "VoiceOver composite summary card must exist")
        XCTAssertEqual(voCard.label, "Accessibility Benchmark Summary Card")
        let readout = (voCard.value as? String) ?? ""
        XCTAssertTrue(readout.contains("Dynamic Type:"), "Dynamic Type readout missing from accessibilityValue: \(readout)")
        XCTAssertTrue(readout.contains("Reduce Motion:"), "Reduce Motion readout missing from accessibilityValue: \(readout)")
        XCTAssertTrue(readout.contains("Reduce Transparency:"), "Reduce Transparency readout missing from accessibilityValue: \(readout)")
        XCTAssertGreaterThan(voCard.frame.width, 0)
        XCTAssertLessThanOrEqual(voCard.frame.maxX, app.frame.maxX + 1.0, "Accessibility card must not clip horizontally")
    }

    /// Invoked explicitly by verify.sh after `xcrun simctl ui <udid> content_size accessibility-extra-large`.
    func testSuiteD_DynamicTypeAccessibilityReflow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-benchmark-tab", "3"]
        app.launch()

        let voCard = app.otherElements["suiteD.voiceOverCard"]
        for _ in 0..<5 where !voCard.exists || !voCard.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(voCard.waitForExistence(timeout: 8), "VoiceOver composite summary card must exist under AX Dynamic Type")
        let readout = (voCard.value as? String) ?? ""
        XCTAssertTrue(readout.contains("AX=true"), "Under accessibility-extra-large, adaptive layout must report AX=true (got: \(readout))")
        XCTAssertGreaterThan(voCard.frame.width, 0)
        XCTAssertLessThanOrEqual(voCard.frame.maxX, app.frame.maxX + 1.0, "AX layout must not overflow viewport width")
    }
}
