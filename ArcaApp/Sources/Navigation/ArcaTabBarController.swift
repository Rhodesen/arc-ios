import UIKit

@MainActor
struct ArcaTabDestination {
    let id: String
    let title: String
    let symbol: String
    let selectedSymbol: String
    let navigationController: UINavigationController
}

/// Optional protocol implemented by root tab view controllers so the floating dock
/// can bind iOS 26 UIScrollEdgeElementContainerInteraction to their primary scroll view.
@MainActor
protocol ArcaScrollEdgeProviding: AnyObject {
    var primaryScrollView: UIScrollView { get }
}

/// Native UITabBarController shell hosting Arca's 3 primary sections (`资料库`, `空间`, `插件`)
/// plus the detached circular Liquid Glass `+` action dock.
/// Automatically injects bottom `additionalSafeAreaInsets` so list content is never covered,
/// and smoothly hides the dock whenever a tab pushes a secondary detail screen.
@MainActor
final class ArcaTabBarController: UITabBarController, UINavigationControllerDelegate {

    private let destinations: [ArcaTabDestination]
    private let dockView: ArcaFloatingDockView
    private var isDockHidden = false

    private static let dockSafeAreaClearance: CGFloat = 74

    init(destinations: [ArcaTabDestination], onImportIPA: @escaping () -> Void) {
        self.destinations = destinations
        let specs = destinations.map {
            ArcaFloatingDockView.TabSpec(
                id: $0.id,
                title: $0.title,
                symbol: $0.symbol,
                selectedSymbol: $0.selectedSymbol
            )
        }
        var selectHandler: ((Int) -> Void)?
        self.dockView = ArcaFloatingDockView(
            tabs: specs,
            onSelectTab: { idx in selectHandler?(idx) },
            onImportIPA: onImportIPA
        )
        super.init(nibName: nil, bundle: nil)

        selectHandler = { [weak self] idx in
            self?.selectDestination(at: idx)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ArcaTheme.canvasBackground

        viewControllers = destinations.map(\.navigationController)
        for dest in destinations {
            dest.navigationController.delegate = self
            dest.navigationController.additionalSafeAreaInsets.bottom = Self.dockSafeAreaClearance
        }

        // Hide stock UITabBar so our native Liquid Glass 3-tab + detached '+' dock owns bottom chrome
        if #available(iOS 18.0, *) {
            setTabBarHidden(true, animated: false)
        } else {
            tabBar.isHidden = true
        }

        dockView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dockView)
        NSLayoutConstraint.activate([
            dockView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 18),
            dockView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -18),
            dockView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -6),
        ])

        bindActiveScrollEdge()
    }

    private func selectDestination(at index: Int) {
        guard index >= 0, index < destinations.count else { return }
        selectedIndex = index
        bindActiveScrollEdge()
    }

    private func bindActiveScrollEdge() {
        guard selectedIndex >= 0, selectedIndex < destinations.count else { return }
        let nav = destinations[selectedIndex].navigationController
        if let provider = nav.topViewController as? ArcaScrollEdgeProviding {
            dockView.bindScrollEdge(to: provider.primaryScrollView)
        } else {
            dockView.bindScrollEdge(to: nil)
        }
    }

    // MARK: - UINavigationControllerDelegate

    func navigationController(
        _ navigationController: UINavigationController,
        willShow viewController: UIViewController,
        animated: Bool
    ) {
        let isRoot = (navigationController.viewControllers.first === viewController)
        navigationController.additionalSafeAreaInsets.bottom = isRoot ? Self.dockSafeAreaClearance : 0
        setDockHidden(!isRoot, animated: animated)
        if isRoot, let provider = viewController as? ArcaScrollEdgeProviding {
            dockView.bindScrollEdge(to: provider.primaryScrollView)
        } else {
            dockView.bindScrollEdge(to: nil)
        }
    }

    private func setDockHidden(_ hidden: Bool, animated: Bool) {
        guard hidden != isDockHidden else { return }
        isDockHidden = hidden

        let apply = {
            self.dockView.alpha = hidden ? 0 : 1
            self.dockView.transform = hidden ? CGAffineTransform(translationX: 0, y: 28) : .identity
        }
        dockView.isUserInteractionEnabled = !hidden

        if animated {
            ArcaTheme.animate(apply)
        } else {
            apply()
        }
    }
}
