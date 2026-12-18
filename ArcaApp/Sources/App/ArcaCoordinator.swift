import UIKit

/// Centralized navigation, modal presentation, and external document handoff coordinator for Arca UIKit Shell.
@MainActor
final class ArcaCoordinator {
    let environment: ArcaEnvironment
    private(set) var rootTabController: ArcaTabBarController!
    private var ipaImportCoordinator: IPAImportCoordinator?

    private struct PendingIncomingFile {
        let stagedURL: URL
        let originalFileName: String
        let isIPA: Bool
    }

    private var rootHasAppeared = false
    private var pendingIncomingFile: PendingIncomingFile?
    private var pendingIncomingRemoteIPA: URL?
    private var pendingAlert: (title: String, message: String)?
    private var deferredIPAAfterLogin: URL?

    init(environment: ArcaEnvironment) {
        self.environment = environment
    }

    func makeRootViewController() -> UIViewController {
        let libraryVC = LibraryViewController(environment: environment, coordinator: self)
        let libraryNav = makeTabNavigationController(root: libraryVC)

        var tabs: [ArcaTabDestination] = [
            ArcaTabDestination(
                id: "library",
                title: L("Library"),
                symbol: "square.grid.2x2",
                selectedSymbol: "square.grid.2x2.fill",
                navigationController: libraryNav
            )
        ]

        if environment.featureFlags.showSpacesTab {
            let spacesVC = MinimalTabPlaceholderViewController(
                title: L("Spaces"),
                symbol: "rectangle.stack",
                heading: L("Containers & Spaces"),
                detail: L("Manage isolated app instances, data snapshots, and multi-containers in a future update.")
            )
            tabs.append(
                ArcaTabDestination(
                    id: "spaces",
                    title: L("Spaces"),
                    symbol: "rectangle.stack",
                    selectedSymbol: "rectangle.stack.fill",
                    navigationController: makeTabNavigationController(root: spacesVC)
                )
            )
        }

        let settingsVC = SettingsViewController(environment: environment, coordinator: self)
        tabs.append(
            ArcaTabDestination(
                id: "settings",
                title: L("Settings"),
                symbol: "gearshape",
                selectedSymbol: "gearshape.fill",
                navigationController: makeTabNavigationController(root: settingsVC)
            )
        )

        let tabController = ArcaTabBarController(destinations: tabs, environment: environment) { [weak self] in
            self?.notifyRootDidAppear()
        }
        self.rootTabController = tabController
        return tabController
    }

    private func makeTabNavigationController(root: UIViewController) -> UINavigationController {
        let nav = UINavigationController(rootViewController: root)
        ArcaTheme.configureNavigationBar(nav.navigationBar, prefersLargeTitles: true)
        return nav
    }

    func notifyRootDidAppear() {
        rootHasAppeared = true
        deliverPendingExternalFileIfReady()
    }

    // MARK: - Navigation Flows

    func showAccountLogin(from navigationController: UINavigationController?) {
        if environment.store.account.isSignedIn {
            let vc = AccountLoginViewController(environment: environment)
            vc.hidesBottomBarWhenPushed = true
            navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
        } else {
            presentSignInSheet(onSignedIn: nil)
        }
    }

    func presentSignInSheet(onSignedIn: (() -> Void)? = nil) {
        guard let presenter = topMostPresenter() else { return }
        let vc = AccountLoginViewController(environment: environment, onSignInCompleted: onSignedIn)
        let nav = UINavigationController(rootViewController: vc)
        ArcaTheme.configureNavigationBar(nav.navigationBar, prefersLargeTitles: false)
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = false
        }
        presenter.present(nav, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    func showDevicePairing(from navigationController: UINavigationController?) {
        let vc = DevicePairingViewController(environment: environment)
        vc.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    func showAnisetteSettings(from navigationController: UINavigationController?) {
        let vc = AnisetteSettingsViewController(environment: environment)
        vc.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    func showAppIDs(from navigationController: UINavigationController?) {
        let vc = AppIDsViewController(environment: environment)
        vc.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    func showAppDetail(appID: String, from navigationController: UINavigationController?) {
        let vc = AppDetailViewController(appID: appID, environment: environment)
        vc.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    func presentIPAImport() {
        guard let presenter = topMostPresenter() else { return }
        let importer = IPAImportCoordinator(environment: environment, coordinator: self)
        importer.onFinished = { [weak self] in
            self?.ipaImportCoordinator = nil
        }
        self.ipaImportCoordinator = importer
        importer.start(from: presenter)
    }

    func presentIPAImportFromURL() {
        guard let presenter = topMostPresenter() else { return }
        guard let engine = environment.realEngine else {
            presentAlert(title: L("Import IPA from URL"), message: L("Offline UI mode cannot download or sign remote IPAs."))
            return
        }

        let alert = UIAlertController(
            title: L("Import IPA from URL"),
            message: L("Enter a direct HTTPS link to an IPA file. Signing and installation will begin automatically after download."),
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.placeholder = "https://example.com/App.ipa"
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.clearButtonMode = .whileEditing
            field.returnKeyType = .done

            // Zero-nag clipboard check: only read pasteboard if iOS detects a probable web URL.
            UIPasteboard.general.detectPatterns(for: [.probableWebURL]) { [weak field] result in
                guard case .success(let patterns) = result, patterns.contains(.probableWebURL) else { return }
                Task { @MainActor in
                    guard let field,
                          (field.text ?? "").isEmpty,
                          let str = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                          str.lowercased().hasPrefix("https://"),
                          let candidate = URL(string: str),
                          let host = candidate.host, !host.isEmpty else { return }
                    field.text = str
                }
            }
        }

        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Download & Import"), style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            let raw = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !raw.isEmpty else { return }

            if raw.lowercased().hasPrefix("http://") {
                self.presentAlert(
                    title: L("HTTP Not Supported"),
                    message: L("Please use a direct https:// IPA link to ensure TLS verification and download integrity.")
                )
                return
            }

            let normalized = raw.contains("://") ? raw : "https://\(raw)"
            guard let url = URL(string: normalized),
                  url.scheme?.lowercased() == "https",
                  let host = url.host, !host.isEmpty else {
                self.presentAlert(
                    title: L("Invalid URL"),
                    message: L("Please enter a valid https:// IPA download link.")
                )
                return
            }

            self.rootTabController?.selectedIndex = 0
            engine.downloadIPAFromURL(url) { [weak self] localIPAURL in
                self?.presentSigningFlow(for: localIPAURL, fromPicker: true)
            }
        })

        presenter.present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    func presentSigningFlow(for ipaURL: URL, fromPicker: Bool, onDismiss: (() -> Void)? = nil) {
        if environment.realEngine != nil && !environment.store.account.isSignedIn {
            // Smooth Zeus-like handoff: sign in first, then automatically open the IPA signing preflight!
            deferredIPAAfterLogin = ipaURL
            presentSignInSheet { [weak self] in
                guard let self, let pendingIPA = self.deferredIPAAfterLogin else { return }
                self.deferredIPAAfterLogin = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    self.presentSigningFlow(for: pendingIPA, fromPicker: fromPicker, onDismiss: onDismiss)
                }
            }
            return
        }

        guard let presenter = topMostPresenter() else {
            onDismiss?()
            return
        }
        let vc = SigningPlanViewController(
            environment: environment,
            ipaURL: ipaURL,
            fromPicker: fromPicker,
            onClose: onDismiss
        )
        let nav = UINavigationController(rootViewController: vc)
        ArcaTheme.configureNavigationBar(nav.navigationBar, prefersLargeTitles: false)
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        presenter.present(nav, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    // MARK: - Synchronous Security-Scoped External File Handoff (Open-In / Share Sheet)

    func enqueueExternalURLs(_ contexts: Set<UIOpenURLContext>) {
        guard let url = contexts.first?.url else { return }
        if !url.isFileURL {
            handleCustomSchemeURL(url)
            return
        }
        let ext = url.pathExtension.lowercased()
        let isIPA = (ext == "ipa")
        let pairingExts: Set<String> = ["plist", "xml", "mobiledevicepairing", "mobiledevicepair"]
        let isPairing = pairingExts.contains(ext)
        guard isIPA || isPairing else { return }

        // Synchronously acquire security-scoped access and stage into private inbox BEFORE returning to UIKit!
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        let inboxDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("arca-inbox-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let stagedURL = inboxDir.appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)
            var coordErr: NSError?
            var copyErr: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordErr) { target in
                do {
                    try FileManager.default.copyItem(at: target, to: stagedURL)
                } catch {
                    copyErr = error
                }
            }
            if let err = coordErr ?? copyErr {
                try? FileManager.default.removeItem(at: inboxDir)
                presentAlert(
                    title: L("Unable to Read File"),
                    message: L("Could not read \"%@\" (%@). Make sure the file is downloaded locally and try again.", url.lastPathComponent, err.localizedDescription)
                )
                return
            }
        } catch {
            try? FileManager.default.removeItem(at: inboxDir)
            return
        }

        pendingIncomingFile = PendingIncomingFile(
            stagedURL: stagedURL,
            originalFileName: url.lastPathComponent,
            isIPA: isIPA
        )
        if rootHasAppeared {
            deliverPendingExternalFileIfReady()
        }
    }

    private func handleCustomSchemeURL(_ url: URL) {
        guard url.scheme?.lowercased() == "arca" else { return }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let hostAction = url.host?.lowercased() ?? ""
        let pathAction = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let action = hostAction.isEmpty ? pathAction : hostAction
        guard action == "install" else { return }

        guard let rawParam = comps?.queryItems?.first(where: { $0.name.lowercased() == "url" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawParam.isEmpty else {
            enqueueOrPresentAlert(
                title: L("Invalid URL"),
                message: L("The Arca install link is missing a valid https:// IPA URL.")
            )
            return
        }

        if rawParam.lowercased().hasPrefix("http://") {
            enqueueOrPresentAlert(
                title: L("HTTP Not Supported"),
                message: L("Please use a direct https:// IPA link to ensure TLS verification and download integrity.")
            )
            return
        }

        guard let remoteURL = URL(string: rawParam),
              remoteURL.scheme?.lowercased() == "https",
              let host = remoteURL.host, !host.isEmpty else {
            enqueueOrPresentAlert(
                title: L("Invalid URL"),
                message: L("Please enter a valid https:// IPA download link.")
            )
            return
        }

        pendingIncomingRemoteIPA = remoteURL
        if rootHasAppeared {
            deliverPendingExternalFileIfReady()
        }
    }

    private func enqueueOrPresentAlert(title: String, message: String) {
        if rootHasAppeared {
            presentAlert(title: title, message: message)
        } else {
            pendingAlert = (title, message)
        }
    }

    private func deliverPendingExternalFileIfReady() {
        guard rootHasAppeared else { return }
        if let alert = pendingAlert {
            pendingAlert = nil
            presentAlert(title: alert.title, message: alert.message)
            return
        }
        if let remoteURL = pendingIncomingRemoteIPA {
            pendingIncomingRemoteIPA = nil
            deliverIncomingRemoteIPA(remoteURL)
            return
        }
        guard let incoming = pendingIncomingFile else { return }
        pendingIncomingFile = nil

        let deliver = { [weak self] in
            guard let self else { return }
            if incoming.isIPA {
                self.rootTabController?.selectedIndex = 0
                if self.environment.realEngine != nil {
                    self.presentSigningFlow(for: incoming.stagedURL, fromPicker: true)
                } else {
                    try? FileManager.default.removeItem(at: incoming.stagedURL.deletingLastPathComponent())
                }
                return
            }

            if let engine = self.environment.realEngine {
                let alert = UIAlertController(
                    title: L("Import Pairing File?"),
                    message: L("Received \"%@\". Confirm to validate and save it to Keychain.", incoming.originalFileName),
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel) { _ in
                    try? FileManager.default.removeItem(at: incoming.stagedURL.deletingLastPathComponent())
                })
                alert.addAction(UIAlertAction(title: L("Import"), style: .default) { _ in
                    engine.importPairingFile(url: incoming.stagedURL, fromPicker: true)
                })
                self.topMostPresenter()?.present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
            } else {
                try? FileManager.default.removeItem(at: incoming.stagedURL.deletingLastPathComponent())
            }
        }

        if let presented = rootTabController?.presentedViewController {
            presented.dismiss(animated: false) {
                deliver()
            }
        } else {
            deliver()
        }
    }

    private func deliverIncomingRemoteIPA(_ remoteURL: URL) {
        let deliver = { [weak self] in
            guard let self else { return }
            guard let engine = self.environment.realEngine else {
                self.presentAlert(
                    title: L("Import IPA from URL"),
                    message: L("Offline UI mode cannot download or sign remote IPAs.")
                )
                return
            }
            guard let presenter = self.topMostPresenter() else { return }
            let host = remoteURL.host ?? remoteURL.absoluteString
            let filename = remoteURL.lastPathComponent.isEmpty ? "App.ipa" : remoteURL.lastPathComponent
            let alert = UIAlertController(
                title: L("Import IPA from Link?"),
                message: L("Download \"%@\" from %@ and review its signing plan before installing?", filename, host),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: L("Download & Import"), style: .default) { [weak self] _ in
                guard let self else { return }
                self.rootTabController?.selectedIndex = 0
                engine.downloadIPAFromURL(remoteURL) { [weak self] localIPAURL in
                    self?.presentSigningFlow(for: localIPAURL, fromPicker: true)
                }
            })
            presenter.present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
        }

        if let presented = rootTabController?.presentedViewController {
            presented.dismiss(animated: false) {
                deliver()
            }
        } else {
            deliver()
        }
    }

    private func presentAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L("OK"), style: .default))
        topMostPresenter()?.present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    var isSensitiveScreenVisible: Bool {
        guard let top = topMostPresenter() else { return false }
        if top is AccountLoginViewController { return true }
        if let nav = top as? UINavigationController, nav.topViewController is AccountLoginViewController {
            return true
        }
        if let tab = top as? UITabBarController,
           let nav = tab.selectedViewController as? UINavigationController,
           nav.topViewController is AccountLoginViewController {
            return true
        }
        return false
    }

    private func topMostPresenter() -> UIViewController? {
        var current: UIViewController? = rootTabController
        while let presented = current?.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }
}
