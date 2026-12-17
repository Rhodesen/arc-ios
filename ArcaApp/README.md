# ArcaApp (Stage 1 Home Visual Overhaul + In-App Floating Task Capsule — D01-R2)

Pure UIKit, Apple native system-blue & semantic neutral product UI target for **Arca** (`MinimumOSVersion = 16.0`, single Bundle ID, zero ActivityKit / Widget Extension).

## Architecture

- **In-App Floating Task Capsule (`Sources/Navigation/ArcaTaskCapsuleOverlay.swift`)**:
  - Hosted on `ArcaTabBarController`, anchored directly beneath iPhone's native Dynamic Island / top safe area (`safeAreaLayoutGuide.topAnchor + 4`) with pass-through hit testing.
  - Native `UIGlassEffect(.regular)` on iOS 26+, native `UIBlurEffect(.systemChromeMaterial)` on iOS 16–25, opaque semantic surface when Reduce Transparency is enabled.
  - Completely hidden when idle (`activeTask == nil`); expands on tap into a detailed task panel (real progress, live elapsed timer, timestamped logs, cancel/retry/close actions) and auto-dismisses when completed.
  - Live mode (`ArcaLiveEmptyStore`) strictly keeps `activeTask == nil` until real P05/P06 signing, install, and renewal engines are connected.
- **Home (`LibraryViewController` + `LibraryAppCell`)**:
  - `Arca` large title + `Application Library` subtitle + refined native circular `+` button (no home avatar).
  - `已安装应用` header + lightweight `systemBlue` `全部续签`.
  - App cards with original aspect-preserved app icon, name, developer signing subtitle, interactive right-side validity pill (`6 DAYS` / `1 DAY` / `EXPIRED` / `UNKNOWN` / spinner / `DONE` — zero horizontal progress bar), and isolated tap behavior.
- **Bottom Navigation (`ArcaTabBarController`)**:
  - Stock native `UITabBarController` (`资料库`, `空间`, `设置`), native iOS 26 Liquid Glass (`tabBarMinimizeBehavior = .never`), native iOS 16–25 fallback, selection haptics.
