import UIKit

@MainActor
struct ArcaTabDestination {
    let id: String
    let title: String
    let symbol: String
    let selectedSymbol: String
    let navigationController: UINavigationController
}

/// Pure native UITabBarController hosting Arca's 3 primary tabs (`资源库`, `空间`, `设置`)
/// and the Graphite Glass status capsule beneath the Dynamic Island.
/// - Selected tab: Glacier Blue (#8BBCEB)
/// - Unselected tabs: Mist Silver Gray (#A5ADB6)
/// - Native Liquid Glass container on iOS 26+, clean Graphite Gray fallback on iOS 16–25.
@MainActor
final class ArcaTabBarController: UITabBarController, UITabBarControllerDelegate, UINavigationControllerDelegate {

    private let destinations: [ArcaTabDestination]
    private let environment: ArcaEnvironment
    private let onDidAppearOnce: (() -> Void)?
    private let statusCapsuleOverlay = ArcaTaskCapsuleOverlay()
    private var observerID: UUID?
    private var didTriggerStartupCheck = false

    private var isShowingLibraryRoot: Bool {
        guard selectedIndex == 0,
              let libraryNav = destinations.first?.navigationController else {
            return false
        }
        return libraryNav.viewControllers.count <= 1 && presentedViewController == nil
    }

    init(
        destinations: [ArcaTabDestination],
        environment: ArcaEnvironment,
        onDidAppearOnce: (() -> Void)? = nil
    ) {
        self.destinations = destinations
        self.environment = environment
        self.onDidAppearOnce = onDidAppearOnce
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    deinit {
        if let observerID {
            let env = environment
            Task { @MainActor in
                env.removeObserver(observerID)
            }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ArcaTheme.canvasBackground
        configureTabBarAppearance()
        delegate = self

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            tabBarMinimizeBehavior = .never
        }
        #endif

        viewControllers = destinations.enumerated().map { index, dest in
            let item = UITabBarItem(
                title: dest.title,
                image: UIImage(systemName: dest.symbol),
                selectedImage: UIImage(systemName: dest.selectedSymbol)
            )
            item.tag = index
            item.accessibilityIdentifier = "arca.tab.\(dest.id)"
            dest.navigationController.tabBarItem = item
            dest.navigationController.delegate = self
            return dest.navigationController
        }

        _ = GeneralPreferences.sessionStart
        selectedIndex = destinations.firstIndex { $0.id == GeneralPreferences.startTab } ?? 0
        mountStatusCapsuleOverlay()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        syncCapsuleVisibility()
        guard !didTriggerStartupCheck else { return }
        didTriggerStartupCheck = true
        environment.store.checkConnectionOnLaunch()
        onDidAppearOnce?()
    }

    private func configureTabBarAppearance() {
        tabBar.tintColor = ArcaTheme.accent
        tabBar.unselectedItemTintColor = ArcaTheme.secondaryText

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // Preserve system iOS 26+ native Liquid Glass tab bar capsule without custom background override.
            return
        }
        #endif

        // Restrained Graphite Gray native tab bar on iOS 16–25
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.backgroundColor = ArcaTheme.surfaceBackground.withAlphaComponent(0.92)
        appearance.stackedLayoutAppearance.selected.iconColor = ArcaTheme.accent
        appearance.stackedLayoutAppearance.selected.titleTextAttributes = [.foregroundColor: ArcaTheme.accent]
        appearance.stackedLayoutAppearance.normal.iconColor = ArcaTheme.secondaryText
        appearance.stackedLayoutAppearance.normal.titleTextAttributes = [.foregroundColor: ArcaTheme.secondaryText]
        tabBar.standardAppearance = appearance
        tabBar.scrollEdgeAppearance = appearance
    }

    private func mountStatusCapsuleOverlay() {
        statusCapsuleOverlay.translatesAutoresizingMaskIntoConstraints = false
        statusCapsuleOverlay.onCancelTask = { [weak self] in
            self?.environment.store.cancelActiveTask()
        }
        statusCapsuleOverlay.onCancelSubTask = { [weak self] taskID in
            self?.environment.store.cancelSubTask(id: taskID)
        }
        statusCapsuleOverlay.onRetryTask = { [weak self] in
            self?.environment.store.retryActiveTask()
        }
        statusCapsuleOverlay.onAutoDismiss = { [weak self] id in
            self?.environment.store.clearTransientCapsule(matchingID: id)
        }
        statusCapsuleOverlay.onUserDismiss = { [weak self] in
            self?.environment.store.dismissCapsuleByUser()
        }
        view.addSubview(statusCapsuleOverlay)
        NSLayoutConstraint.activate([
            statusCapsuleOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            statusCapsuleOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusCapsuleOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusCapsuleOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        statusCapsuleOverlay.render(model: environment.store.statusCapsule)
        syncCapsuleVisibility()
        observerID = environment.addObserver { [weak self] in
            guard let self else { return }
            self.statusCapsuleOverlay.render(model: self.environment.store.statusCapsule)
            self.syncCapsuleVisibility()
        }
    }

    private func syncCapsuleVisibility() {
        let allowed = isShowingLibraryRoot
        statusCapsuleOverlay.isHidden = !allowed
        statusCapsuleOverlay.isUserInteractionEnabled = allowed
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        ArcaTheme.lightImpactHaptic()
        if #available(iOS 18.0, *), let nav = viewController as? UINavigationController {
            let shouldHide = nav.viewControllers.count > 1
            if isTabBarHidden != shouldHide {
                setTabBarHidden(shouldHide, animated: false)
            }
        }
        syncCapsuleVisibility()
    }

    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) {
        let isRoot = (navigationController.viewControllers.first === viewController)
        let allowed = (selectedIndex == 0) && isRoot && (presentedViewController == nil)
        statusCapsuleOverlay.isHidden = !allowed
        statusCapsuleOverlay.isUserInteractionEnabled = allowed

        // On iOS 18+/26+, floating Liquid Glass tab bar bleeds through pushed views during interactive swipe-back
        // when controlled by legacy `hidesBottomBarWhenPushed`. Drive it cleanly via `setTabBarHidden` instead.
        if #available(iOS 18.0, *) {
            if !isRoot && viewController.hidesBottomBarWhenPushed {
                viewController.hidesBottomBarWhenPushed = false
            }
            if !isRoot {
                if !isTabBarHidden {
                    setTabBarHidden(true, animated: animated && !UIAccessibility.isReduceMotionEnabled)
                }
            } else if let tc = navigationController.transitionCoordinator, tc.isInteractive {
                // Keep the floating Liquid Glass tab bar hidden while the user drags across the detail screen.
                // Reveal it smoothly ONLY once the pop gesture commits back to the root screen.
                tc.notifyWhenInteractionChanges { [weak self, weak navigationController] ctx in
                    guard let self, let nav = navigationController else { return }
                    if !ctx.isCancelled && nav.viewControllers.count <= 1 {
                        self.setTabBarHidden(false, animated: !UIAccessibility.isReduceMotionEnabled)
                    }
                }
            } else if isTabBarHidden {
                setTabBarHidden(false, animated: animated && !UIAccessibility.isReduceMotionEnabled)
            }
        }
    }

    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        if #available(iOS 18.0, *) {
            let shouldHide = navigationController.viewControllers.count > 1
            if isTabBarHidden != shouldHide {
                setTabBarHidden(shouldHide, animated: animated && !UIAccessibility.isReduceMotionEnabled)
            }
        }
        syncCapsuleVisibility()
    }
}
