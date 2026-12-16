# Arca Standalone UIKit Visual Engineering Benchmark

Independent pure-UIKit test project validating Arca's UIKit Native Design Engineering System.
**Completely isolated** from existing Arca app targets (`Package.swift`, `Modules/`, `Research/SigningLab/`, `Research/AuthEngine/`, `Research/TransportPrototype/`, `Research/Preview/`).

## Constraints Enforced
- **100% Pure UIKit + Swift + Programmatic Auto Layout** (zero SwiftUI, zero `UIHostingController`, zero `WKWebView`/`UIWebView`).
- **Minimum Deployment Target**: `iOS 16.0`.
- **Zero Fake Glass**: Native Liquid Glass (`UIGlassEffect`, `UIGlassContainerEffect`, `.glass()`, `.prominentGlass()`, `.clearGlass()`, `UIScrollEdgeElementContainerInteraction`, `UICornerConfiguration`, `tabBarMinimizeBehavior`, `UIBarButtonItem.Style.prominent` / `hidesSharedBackground`) is enabled **strictly** when compiled with iOS 26+ SDK (`#if compiler(>=6.2)`) and running on `iOS 26.0+` with Reduce Transparency disabled.
- **Honest iOS 16–25 Fallback**: Older iOS versions and Reduce Transparency render clean, opaque native UIKit controls (`UIButton.Configuration.filled()` / `.tinted()` / `.gray()`, semantic surfaces + 1 px hairline borders) with **zero `UIBlurEffect` / fake gradient / shadow imitation**, and display an explicit runtime mode banner.

## Four Benchmark Suites
1. **Suite A — Liquid Glass** (`Sources/SuiteA_LiquidGlassViewController.swift`): `UIGlassEffect` (`.regular`, `.clear`, `isInteractive`, `tintColor`), `UIGlassContainerEffect` spacing & interactive merge/morph toggle, `.prominentGlass()` / `.glass()` / `.clearGlass()` buttons, floating navigation control bar with `UIScrollEdgeElementContainerInteraction`, and opaque scrolling content layer.
2. **Suite B — Native Components** (`Sources/SuiteB_NativeComponentsViewController.swift`): `UINavigationController` + `UINavigationBar` (large titles, `UIMenu`, `hidesSharedBackground`), `UITabBarController`, `UISearchController`, `UICollectionView` (Compositional Layout list + `UICollectionViewDiffableDataSource` + `UIListContentConfiguration` + `UIBackgroundConfiguration` + `reconfigureItems`), and `UITableView` (`UITableViewDiffableDataSource`).
3. **Suite C — Motion** (`Sources/SuiteC_MotionViewController.swift`): Native transitions (`UIViewController.Transition.zoom` on iOS 18+ with iOS 16–17 fallback, `UISheetPresentationController` detents), 1:1 `UIPanGestureRecognizer` scrubbing + interruptible `UIViewPropertyAnimator`, `UIScrollView` deceleration projection, and dynamic expandable state with `UIFeedbackGenerator` + `UIAccessibility.isReduceMotionEnabled`.
4. **Suite D — Visual Quality** (`Sources/SuiteD_VisualQualityViewController.swift`): Complete `UIFont.TextStyle` scale, Dynamic Type AX1–AX5 horizontal-to-vertical reflow, live Safe Area / `readableContentGuide` / viewport geometry metrics (zero `UIScreen.main.bounds`), Light/Dark semantic swatches with live appearance toggle, and VoiceOver grouped summary card with `accessibilityCustomActions`.

## Verification Split

### L1 — Linux Static Verification (Executed Locally)
```bash
python3 .agents/skills/uikit-native-design/scripts/verify_uikit_static.py
```

### L2 & L3 — macOS Runner / Xcode / Simulator Verification (Manual `workflow_dispatch` Only)
Run on a standard macOS runner (`XCODE_MODE=legacy16` on `macos-15` for iOS 16–25 fallback; `XCODE_MODE=ios26` on `macos-26` for native iOS 26+ Liquid Glass):
```bash
XCODE_MODE=ios26 bash Research/UIKitBenchmark/verify.sh
```
Outputs:
- `artifacts/logs/toolchain.txt`, `typecheck.log`, `build.log`, `xcuitest.log`, `xcuitest-ax.log`
- `artifacts/screens/<Device>-<suiteA..D>-<light|dark>.png` and `<Device>-<suiteB|suiteD>-light-ax.png`
- `artifacts/visual-report.json` and `artifacts/visual-report.md` (via zero-dependency `visual_check.py`)

> Note: Automated pixel/luminance signals validate PNG integrity, non-blank rendering, Light/Dark & Dynamic Type response, and baseline drift triage only. They never replace human HIG visual inspection or L4 real-device verification.

### L4 — Real iPhone Acceptance (iOS 26+ Device)
Execute `.agents/skills/uikit-native-design/checklists/device-acceptance.md` on physical iPhone hardware (ProMotion 120 Hz + iOS 26/27).
