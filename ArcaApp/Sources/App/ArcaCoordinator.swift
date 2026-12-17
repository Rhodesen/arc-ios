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
                title: "资料库",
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
                detail: "后续阶段将在此管理独立应用实例、数据快照与多开容器。当前版本聚焦账户、配对、签名与续签核心体验。"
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

        if environment.featureFlags.showPluginsTab {
            let pluginsVC = MinimalTabPlaceholderViewController(
                title: "插件",
                symbol: "puzzlepiece.extension",
                heading: "插件与扩展管理",
                detail: "后续阶段将支持 dylib / framework 兼容校验、按实例注入与安全模式恢复。当前阶段不提供虚假插件列表。"
            )
            tabs.append(
                ArcaTabDestination(
                    id: "plugins",
                    title: "插件",
                    symbol: "puzzlepiece.extension",
                    selectedSymbol: "puzzlepiece.extension.fill",
                    navigationController: makeTabNavigationController(root: pluginsVC)
                )
            )
        }

        let tabController = ArcaTabBarController(destinations: tabs)
        self.rootTabController = tabController
        return tabController
    }

    private func makeTabNavigationController(root: UIViewController) -> UINavigationController {
        let nav = UINavigationController(rootViewController: root)
        ArcaTheme.configureNavigationBar(nav.navigationBar, prefersLargeTitles: true)
        return nav
    }

    // MARK: - Navigation Flows

    func presentSettings(from presenter: UIViewController) {
        let settingsVC = SettingsViewController(environment: environment, coordinator: self)
        let nav = UINavigationController(rootViewController: settingsVC)
        ArcaTheme.configureNavigationBar(nav.navigationBar, prefersLargeTitles: true)
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = false
            sheet.prefersEdgeAttachedInCompactHeight = true
        }
        presenter.present(nav, animated: !UIAccessibility.isReduceMotionEnabled)
    }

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
        let importer = IPAImportCoordinator(environment: environment)
        importer.onFinished = { [weak self] in
            self?.ipaImportCoordinator = nil
        }
        self.ipaImportCoordinator = importer
        importer.start(from: presenter)
    }

    private func topMostPresenter() -> UIViewController? {
        var current: UIViewController? = rootTabController
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }
}
