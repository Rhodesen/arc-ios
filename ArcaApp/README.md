# ArcaApp (D01 Product UI Prototype)

Pure UIKit, scalable product application target for **Arca** (`MinimumOSVersion = 16.0`, native Liquid Glass on iOS 26+).

## Architecture

- `Sources/DesignSystem/ArcaTheme.swift`: Warm-paper light canvas (`#F7F6F2`), neutral dark canvas (`#1C1C1E`), restrained sage accent (`#829675`), expiry amber (`#B98752`), Dynamic Type `UIFontMetrics`, and Reduce-Motion-aware motion helpers.
- `Sources/Domain/`: Strict protocol seam (`ArcaStoreProviding`) separating UIKit screens from future D13 (device pairing/loopback), P04 (Apple auth), P05 (signing resources & local IPA signing), and P06 (installation & renewal) modules.
  - `ArcaLiveEmptyStore`: Default production store; never fabricates accounts, devices, apps, quotas, or renewals.
  - `ArcaDebugPreviewStore`: Compiled strictly behind `#if ARCA_PREVIEW_MODE` for D01 visual review (`Arca`, `YouTube`, `Delta`, `3/3` active slots, `7/10` App IDs). Users can toggle between Preview Mode and Live Mode inside **设置 → 诊断与日志**.
- `Sources/Navigation/`: `ArcaTabBarController` (`UITabBarController` subclass) + `ArcaFloatingDockView` (`UIGlassContainerEffect` + `UIGlassEffect(.regular)` 3-tab capsule + detached circular `.glass()` `+` menu button + `UIScrollEdgeElementContainerInteraction`, honest opaque fallback on iOS 16–25 and Reduce Transparency).
- `Sources/Screens/`:
  - `Library/`: `LibraryViewController`, `LibraryAppCell`, `AppDetailViewController`
  - `Settings/`: `SettingsViewController`, `AccountLoginViewController`, `DevicePairingViewController`, `AppIDsViewController`
  - `Import/`: `IPAImportCoordinator` (`UIDocumentPickerViewController` + honest preview sheet)
  - `Placeholders/`: `MinimalTabPlaceholderViewController` (Spaces & Plugins navigation placeholders)

## Build (macOS / Xcode 26+)

```bash
bash ArcaApp/build-ipa.sh
```
