import UIKit

/// Centralized navigation and modal presentation coordinator for Arca UIKit Shell.
@MainActor
final class ArcaCoordinator {
    let environment: ArcaEnvironment
    private(set) var rootTabController: ArcaTabBarController!
    private var ipaImportCoordinator: IPAImportCoordinator?

    init(environment: ArcaEnvironment) {
        self.environment = environment
    }

    func makeRootViewController() -> UIViewController {
        let libraryVC = LibraryViewController(environment: environment, coordinator: self)
        let libraryNav = makeTabNavigationController(root: libraryVC)

        var tabs: [ArcaTabDestination] = [
            ArcaTabDestination(
                id: "library",
                title: "资源库",
                symbol: "square.grid.2x2",
                selectedSymbol: "square.grid.2x2.fill",
                navigationController: libraryNav
            )
        ]

        if environment.featureFlags.showSpacesTab {
            let spacesVC = MinimalTabPlaceholderViewController(
                title: "空间",
                symbol: "rectangle.stack",
                heading: "容器与多开空间",
                detail: "后续阶段将在此管理独立应用实例、数据快照与多开容器。当前版本聚焦资料库、签名与续签体验。"
            )
            tabs.append(
                ArcaTabDestination(
                    id: "spaces",
                    title: "空间",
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
                title: "设置",
                symbol: "gearshape",
                selectedSymbol: "gearshape.fill",
                navigationController: makeTabNavigationController(root: settingsVC)
            )
        )

        let tabController = ArcaTabBarController(destinations: tabs, environment: environment)
        self.rootTabController = tabController
        return tabController
    }

    private func makeTabNavigationController(root: UIViewController) -> UINavigationController {
        let nav = UINavigationController(rootViewController: root)
        ArcaTheme.configureNavigationBar(nav.navigationBar, prefersLargeTitles: true)
        return nav
    }

    // MARK: - Navigation Flows

    func showAccountLogin(from navigationController: UINavigationController?) {
        let vc = AccountLoginViewController(environment: environment)
        vc.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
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

    func presentSigningFlow(for ipaURL: URL, fromPicker: Bool, onDismiss: (() -> Void)? = nil) {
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

    func handleExternalURLs(_ contexts: Set<UIOpenURLContext>) {
        guard let url = contexts.first?.url, url.isFileURL else { return }
        let ext = url.pathExtension.lowercased()
        if ext == "ipa" {
            if environment.realEngine != nil {
                presentSigningFlow(for: url, fromPicker: false)
            }
            return
        }
        let pairingExts: Set<String> = ["plist", "xml", "mobiledevicepairing", "mobiledevicepair"]
        if pairingExts.contains(ext), let engine = environment.realEngine {
            let alert = UIAlertController(
                title: "导入本机配对记录？",
                message: "收到外部文件「\(url.lastPathComponent)」。确认后将校验结构并写入本机钥匙串（不会自动撤销已有证书或上传配对文件）。",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "导入", style: .default) { _ in
                engine.importPairingFile(url: url, fromPicker: false)
            })
            topMostPresenter()?.present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
        }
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
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }
}
