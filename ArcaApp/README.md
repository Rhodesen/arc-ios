# ArcaApp (D01-R1 Product UI Prototype)

Pure UIKit, Apple first-party system-blue & semantic neutral product UI target for **Arca** (`MinimumOSVersion = 16.0`, native Liquid Glass on iOS 26+).

## Architecture

- `Sources/DesignSystem/ArcaTheme.swift`: Apple semantic palette (`systemBlue`, `systemGroupedBackground`, `secondarySystemGroupedBackground`, `label`/`secondaryLabel`/`separator`, semantic `systemGreen`/`systemOrange`/`systemRed`), Dynamic Type `UIFontMetrics`, and native account avatar bar image generator.
- `Sources/Navigation/ArcaTabBarController.swift`: Stock native `UITabBarController` (`资料库`, `空间`, `插件`, `tabBarMinimizeBehavior = .never` on iOS 26+). Zero custom tab bars or fake pills.
- `Sources/Domain/`: Strict protocol seam (`ArcaStoreProviding`) separating UIKit screens from D13 / P04 / P05 / P06.
- `Sources/Screens/`:
  - `Library/`: `LibraryViewController` (native top-right shared Liquid Glass `[↻ +]` group + standalone circular Liquid Glass account avatar via `sharesBackground = false` & `.fixedSpace()`), `LibraryAppCell`, `AppDetailViewController`
  - `Settings/`: `SettingsViewController` (native `.pageSheet`, native `.close` Liquid Glass button, `.insetGrouped`), `AccountLoginViewController`, `DevicePairingViewController`, `AppIDsViewController`
  - `Import/`: `IPAImportCoordinator` (`UIDocumentPickerViewController` + honest preview sheet)
  - `Placeholders/`: `MinimalTabPlaceholderViewController` (Spaces & Plugins)
