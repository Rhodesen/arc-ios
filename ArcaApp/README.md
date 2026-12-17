# ArcaApp — Unified Graphite & Glacier Blue Design System (D01-R4)

Pure UIKit, single-target iOS application (`MinimumOSVersion = 16.0`, zero SwiftUI, zero ActivityKit / Widget Extension).

## Unified Design Tokens (`Sources/DesignSystem/ArcaTheme.swift`)

- **Background**: Deep Titanium Black `#080B0E`
- **Glass / Grouped Surface**: Graphite Gray `#20252B`
- **Accent**: Glacier Blue `#8BBCEB`
- **Secondary**: Mist Silver Gray `#A5ADB6`
- **Primary Text**: Soft White `#F2F4F7`
- **Semantic Status**: Restrained Green `#5EC28B`, Measured Amber `#E0A254`, System Red
- Zero purple glow, zero decorative gradients, zero heavy shadows.

## Key Modules

- `Sources/Screens/Library/LibraryViewController.swift`: Native iOS 26/27 large title (`资源库`), native Glacier Blue Refresh & Add bar buttons that smoothly fade out while the top status capsule is visible and restore without layout shift, independent Graphite Glass cards with 12pt spacing, tap no-op + long-press native context menu.
- `Sources/Screens/Library/LibraryAppCell.swift`: Unified Graphite Glass cards (`UIGlassEffect(.regular)` on iOS 26+, Graphite `#20252B` fallback on iOS 16–25) with unified Glacier Blue glass `续签` button.
- `Sources/Navigation/ArcaTaskCapsuleOverlay.swift`: Custom in-app Graphite Glass status capsule beneath the Dynamic Island (startup connection check, 1.8s success fade-out, ongoing task display, persistent error until recovery).
- `Sources/Navigation/ArcaTabBarController.swift`: Native 3-tab Liquid Glass `UITabBarController` (`资源库`, `空间`, `设置`, Glacier Blue selected / Mist Silver unselected).
- `Sources/Screens/Settings/SettingsViewController.swift`: Restrained Graphite & Glacier Blue inset-grouped Settings with zero background glow or decorative gradients.
