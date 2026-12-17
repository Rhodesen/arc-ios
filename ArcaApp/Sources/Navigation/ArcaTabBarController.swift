import UIKit

@MainActor
struct ArcaTabDestination {
    let id: String
    let title: String
    let symbol: String
    let selectedSymbol: String
    let navigationController: UINavigationController
}

/// Pure native UITabBarController hosting Arca's 3 primary tabs (`资料库`, `空间`, `设置`)
/// and the Rex-style in-app floating task capsule anchored strictly beneath the Dynamic Island.
/// Delegates all tab bar Liquid Glass rendering, layout, contrast, and safe areas strictly to UIKit.
@MainActor
final class ArcaTabBarController: UITabBarController, UITabBarControllerDelegate {

    private let destinations: [ArcaTabDestination]
    private let environment: ArcaEnvironment
    private let taskCapsuleOverlay = ArcaTaskCapsuleOverlay()
    private var observerID: UUID?

    init(destinations: [ArcaTabDestination], environment: ArcaEnvironment) {
        self.destinations = destinations
        self.environment = environment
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
        tabBar.tintColor = ArcaTheme.accent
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
            return dest.navigationController
        }

        mountTaskCapsuleOverlay()
    }

    private func mountTaskCapsuleOverlay() {
        taskCapsuleOverlay.translatesAutoresizingMaskIntoConstraints = false
        taskCapsuleOverlay.onCancelTask = { [weak self] in
            self?.environment.store.cancelActiveTask()
        }
        taskCapsuleOverlay.onRetryTask = { [weak self] in
            self?.environment.store.retryActiveTask()
        }
        taskCapsuleOverlay.onDismissTask = { [weak self] in
            self?.environment.store.dismissActiveTask()
        }
        view.addSubview(taskCapsuleOverlay)
        NSLayoutConstraint.activate([
            taskCapsuleOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            taskCapsuleOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            taskCapsuleOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            taskCapsuleOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        taskCapsuleOverlay.render(snapshot: environment.store.activeTask)
        observerID = environment.addObserver { [weak self] in
            guard let self else { return }
            self.taskCapsuleOverlay.render(snapshot: self.environment.store.activeTask)
        }
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        ArcaTheme.lightImpactHaptic()
    }
}
